import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_tabs.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/reconnect_banner.dart';
import 'package:ccpocket/features/session_list/session_list_screen.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/session_list/widgets/connect_form.dart';
import 'package:ccpocket/features/session_list/widgets/home_content.dart';
import 'package:ccpocket/features/session_list/widgets/session_list_app_bar.dart';
import 'package:ccpocket/features/session_list/widgets/session_list_loading_view.dart';
import 'package:ccpocket/features/session_list/widgets/session_reconnect_banner.dart';
import 'package:ccpocket/features/session_list/workspace_shell_screen.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/setup_guide/setup_guide_screen.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/in_app_review_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/services/support_banner_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

class _FakeRevenueCatService extends RevenueCatService {
  _FakeRevenueCatService()
    : super(publicApiKey: '', platform: TargetPlatform.iOS) {
    supporterState.value = const SupporterState.inactive();
    catalogState.value = const SupportCatalogState.unavailable();
  }
}

class _PausedBridgeStub extends BridgeService {
  final _connController = StreamController<BridgeConnectionState>.broadcast();
  BridgeConnectionState _state;
  bool _paused;
  int usageRequests = 0;

  @override
  void requestUsage({bool refreshAntigravity = false}) {
    usageRequests++;
  }

  _PausedBridgeStub({
    BridgeConnectionState initialState = BridgeConnectionState.connected,
    bool backgroundPaused = false,
  }) : _state = initialState,
       _paused = backgroundPaused;

  @override
  Stream<BridgeConnectionState> get connectionStatus => _connController.stream;

  @override
  BridgeConnectionState get currentBridgeConnectionState => _state;

  @override
  bool get isConnected => _state == BridgeConnectionState.connected;

  @override
  bool get isBackgroundConnectionPaused => _paused;

  void emitState(BridgeConnectionState next, {bool? backgroundPaused}) {
    if (backgroundPaused != null) {
      _paused = backgroundPaused;
    }
    _state = next;
    _connController.add(next);
  }

  @override
  void dispose() {
    _connController.close();
    super.dispose();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('BridgeReconnectBanner', () {
    testWidgets('suppresses flashes for background pause and fast reconnects, and shows '
        'banner after delay or on explicit disconnect', (tester) async {
      final bridge = _PausedBridgeStub();
      final connectionCubit = ConnectionCubit(
        BridgeConnectionState.connected,
        bridge.connectionStatus,
      );
      addTearDown(() async {
        await connectionCubit.close();
        bridge.dispose();
      });

      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: BlocProvider<ConnectionCubit>.value(
            value: connectionCubit,
            child: MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: const [Locale('en')],
              theme: AppTheme.darkTheme,
              home: const Scaffold(body: BridgeReconnectBanner()),
            ),
          ),
        ),
      );

      expect(find.byType(ReconnectBanner), findsNothing);

      // Background pause emits disconnected with isBackgroundConnectionPaused:
      // banner must stay hidden.
      bridge.emitState(
        BridgeConnectionState.disconnected,
        backgroundPaused: true,
      );
      await tester.pump();
      expect(find.byType(ReconnectBanner), findsNothing);

      // Fast foreground resume (< 400ms): banner must never appear.
      bridge.emitState(
        BridgeConnectionState.reconnecting,
        backgroundPaused: false,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(ReconnectBanner), findsNothing);

      bridge.emitState(BridgeConnectionState.connected);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ReconnectBanner), findsNothing);

      // Slow foreground reconnect (>= 400ms): banner appears once grace
      // elapses and clears as soon as connected.
      bridge.emitState(BridgeConnectionState.reconnecting);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(ReconnectBanner), findsNothing);

      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(ReconnectBanner), findsOneWidget);

      bridge.emitState(BridgeConnectionState.connected);
      await tester.pump(Duration.zero);
      expect(find.byType(ReconnectBanner), findsNothing);

      // Real disconnect (not background paused) shows banner immediately, and
      // transitioning to reconnecting keeps the banner visible without flash.
      bridge.emitState(
        BridgeConnectionState.disconnected,
        backgroundPaused: false,
      );
      await tester.pump(Duration.zero);
      expect(find.byType(ReconnectBanner), findsOneWidget);

      bridge.emitState(BridgeConnectionState.reconnecting);
      await tester.pump(Duration.zero);
      expect(find.byType(ReconnectBanner), findsOneWidget);
    });
  });

  group('SessionListScreen & WorkspaceShellScreen background resume UX', () {
    Future<void> pumpUi(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
    }

    testWidgets(
      'keeps HomeContent mounted across background suspend and resume without '
      'flashing ConnectForm, SessionListLoadingView, or fast reconnect labels',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(390, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final servers = <WebSocket>[];
        Completer<WebSocket>? heldHandshake;
        final bridge = BridgeService(
          channelFactory: (uri) {
            final pending = heldHandshake;
            if (pending != null) {
              heldHandshake = null;
              return AdapterWebSocketChannel(pending.future);
            }
            final (client, server) = fakes();
            servers.add(server);
            return AdapterWebSocketChannel(client);
          },
        );
        final prefs = await SharedPreferences.getInstance();
        final bots = BotCubit(
          bridge,
          prefs,
          () => bridge.protocolCompatibility == null
              ? null
              : bridge.botCapabilities,
        )..setDisplay(BotDisplay.tabs);
        final settingsCubit = SettingsCubit(prefs);
        final draftService = DraftService(prefs);
        final revenueCatService = _FakeRevenueCatService();
        final reviewService = InAppReviewService(prefs: prefs);
        final supportBannerService = SupportBannerService(
          prefs: prefs,
          reviewService: reviewService,
        );
        final connectionCubit = ConnectionCubit(
          bridge.currentBridgeConnectionState,
          bridge.connectionStatus,
        );
        final activeSessionsCubit = ActiveSessionsCubit(
          const [],
          bridge.sessionList,
        );
        final galleryCubit = GalleryCubit(const [], bridge.galleryStream);
        final fileListCubit = FileListCubit(const [], bridge.fileList);
        final projectHistoryCubit = ProjectHistoryCubit(
          const [],
          bridge.projectHistoryStream,
        );
        final workspaceProjectsCubit = WorkspaceProjectsCubit(
          bridge.projectsState,
          bridge.projectsStream,
        );
        final sessionListCubit = SessionListCubit(bridge: bridge);
        addTearDown(() async {
          await bots.close();
          await sessionListCubit.close();
          await workspaceProjectsCubit.close();
          await projectHistoryCubit.close();
          await fileListCubit.close();
          await galleryCubit.close();
          await activeSessionsCubit.close();
          await connectionCubit.close();
          await settingsCubit.close();
          supportBannerService.dispose();
          reviewService.dispose();
          unawaited(revenueCatService.dispose());
          bridge.dispose();
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<BridgeService>.value(value: bridge),
              RepositoryProvider<DraftService>.value(value: draftService),
              RepositoryProvider<RevenueCatService>.value(
                value: revenueCatService,
              ),
              RepositoryProvider<SupportBannerService>.value(
                value: supportBannerService,
              ),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider<BotCubit>.value(value: bots),
                BlocProvider<ConnectionCubit>.value(value: connectionCubit),
                BlocProvider<ActiveSessionsCubit>.value(
                  value: activeSessionsCubit,
                ),
                BlocProvider<GalleryCubit>.value(value: galleryCubit),
                BlocProvider<FileListCubit>.value(value: fileListCubit),
                BlocProvider<ProjectHistoryCubit>.value(
                  value: projectHistoryCubit,
                ),
                BlocProvider<WorkspaceProjectsCubit>.value(
                  value: workspaceProjectsCubit,
                ),
                BlocProvider<SessionListCubit>.value(value: sessionListCubit),
                BlocProvider<SettingsCubit>.value(value: settingsCubit),
              ],
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: const [Locale('en')],
                theme: AppTheme.darkTheme.copyWith(
                  platform: TargetPlatform.iOS,
                ),
                home: const SessionListScreen(),
              ),
            ),
          ),
        );
        await pumpUi(tester);

        // Initial connect shows SessionListLoadingView until connected.
        bridge.connect('ws://192.168.1.20:8765');
        await tester.runAsync(() async {
          await bridge.connectionStatus
              .firstWhere((s) => s == BridgeConnectionState.connected)
              .timeout(const Duration(seconds: 2));
          servers.last.sendText(
            jsonEncode({
              'type': 'session_list',
              'protocolCapabilities': ['bots_v1'],
              'sessions': const <Map<String, dynamic>>[],
            }),
          );
          servers.last.sendText(
            jsonEncode({
              'type': 'recent_sessions',
              'sessions': [
                {
                  'sessionId': 'recent-1',
                  'provider': 'claude',
                  'projectPath': '/workspace/app',
                  'firstPrompt': 'Fix resume UX',
                  'created': '2026-12-07T00:00:00Z',
                  'modified': '2026-12-07T00:05:00Z',
                  'gitBranch': 'main',
                },
              ],
              'hasMore': false,
            }),
          );
          await Future<void>.delayed(const Duration(milliseconds: 20));
        });
        await pumpUi(tester);

        final homeFinder = find.byType(HomeContent);
        expect(homeFinder, findsOneWidget);
        expect(find.byType(ConnectForm), findsNothing);
        expect(find.byType(SessionListLoadingView), findsNothing);
        expect(find.byType(BotTabs), findsOneWidget);
        expect(bots.state.supported, isTrue);
        final initialHomeElement = tester.element(homeFinder);

        void sendCodexUsage(int used) => servers.last.sendText(
          jsonEncode({
            'type': 'usage_result',
            'providers': [
              {
                'provider': 'codex',
                'fiveHour': {
                  'utilization': used,
                  'resetsAt': '2026-12-12T14:00:00Z',
                },
              },
            ],
          }),
        );
        sendCodexUsage(20);
        await pumpUi(tester);
        expect(find.textContaining('80%', findRichText: true), findsWidgets);

        final running = find.byKey(const ValueKey('running_sessions_header'));
        expect(running, findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('bot_tab_bots')));
        await pumpUi(tester);
        expect(find.byType(SessionListSliverAppBar), findsOneWidget);
        expect(find.byKey(const ValueKey('settings_button')), findsOneWidget);
        expect(find.byKey(const ValueKey('disconnect_button')), findsOneWidget);
        expect(find.textContaining('80%', findRichText: true), findsWidgets);
        expect(running, findsNothing);
        expect(find.byType(FloatingActionButton), findsNothing);
        await tester.tap(find.byKey(const ValueKey('bot_tab_sessions')));
        await pumpUi(tester);
        expect(running, findsOneWidget);

        // 1. Background suspend: socket closes, state becomes disconnected with
        //    isBackgroundConnectionPaused == true. HomeContent stays mounted —
        //    no ConnectForm flash and no skeleton.
        bridge.suspendForBackground();
        await pumpUi(tester);

        expect(homeFinder, findsOneWidget);
        expect(
          identical(tester.element(homeFinder), initialHomeElement),
          isTrue,
        );
        expect(find.byType(ConnectForm), findsNothing);
        expect(find.byType(SessionListLoadingView), findsNothing);
        expect(find.byType(SessionReconnectBanner), findsNothing);
        expect(find.text('Reconnecting…'), findsNothing);

        // 2. Foreground resume with slow handshake: enters reconnecting without
        //    unmounting HomeContent or showing SessionListLoadingView.
        final pendingHandshake = Completer<WebSocket>();
        heldHandshake = pendingHandshake;
        bridge.resumeFromBackground();
        await pumpUi(tester);

        expect(
          bridge.currentBridgeConnectionState,
          BridgeConnectionState.reconnecting,
        );
        expect(homeFinder, findsOneWidget);
        expect(
          identical(tester.element(homeFinder), initialHomeElement),
          isTrue,
        );
        expect(find.byType(ConnectForm), findsNothing);
        expect(find.byType(SessionListLoadingView), findsNothing);

        // Before kReconnectIndicatorDelay (400ms), reconnecting label stays
        // hidden to avoid brief flashes on fast networks.
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.text('Reconnecting…'), findsNothing);
        expect(find.byType(SessionReconnectBanner), findsNothing);

        // Once delay elapses while still reconnecting, status label appears.
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.text('Reconnecting…'), findsOneWidget);

        // The selected Bots tab survives both transport and capability waits.
        await tester.tap(find.byKey(const ValueKey('bot_tab_bots')));
        await pumpUi(tester);
        final cards = find.byKey(const ValueKey('bot_cards_loading'));
        expect(cards, findsOneWidget);
        expect(find.byKey(const ValueKey('bot_create')), findsNothing);

        // Completing the handshake clears the reconnecting label while keeping
        // the exact same HomeContent element mounted.
        final (client, server) = fakes();
        servers.add(server);
        final usageRequest = server.events.firstWhere(
          (event) =>
              event is TextDataReceived &&
              jsonDecode(event.text)['type'] == 'get_usage',
        );
        await tester.runAsync(() async {
          pendingHandshake.complete(client);
          await bridge.connectionStatus
              .firstWhere((s) => s == BridgeConnectionState.connected)
              .timeout(const Duration(seconds: 2));
        });
        await pumpUi(tester);

        expect(cards, findsOneWidget);
        expect(bots.state.botsSelected, isTrue);
        await tester.tap(find.byKey(const ValueKey('bot_tab_sessions')));
        await pumpUi(tester);
        expect(find.text('Reconnecting…'), findsNothing);
        expect(homeFinder, findsOneWidget);
        expect(
          identical(tester.element(homeFinder), initialHomeElement),
          isTrue,
        );

        // Finish protocol negotiation after the transport reconnects.
        server.sendText(jsonEncode({'type': 'session_list', 'sessions': []}));
        await pumpUi(tester);
        await expectLater(usageRequest, completes);
        // An older Bridge without Bots removes the provisional tab bar.
        expect(find.byType(BotTabs), findsNothing);
        sendCodexUsage(42);
        await pumpUi(tester);
        expect(
          bridge.lastUsageResult?.providers.single.fiveHour?.utilization,
          42,
        );

        expect(find.textContaining('58%', findRichText: true), findsWidgets);
        expect(find.textContaining('80%', findRichText: true), findsNothing);

        // 3. Explicit disconnect returns cleanly to the machine picker.
        bridge.disconnect();
        await pumpUi(tester);
        expect(find.byType(ConnectForm), findsOneWidget);
        expect(homeFinder, findsNothing);
      },
    );

    testWidgets(
      'WorkspaceShellScreen preserves open overlays across background suspend '
      'and clears them on explicit disconnect',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1400, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final bridge = _PausedBridgeStub();
        final prefs = await SharedPreferences.getInstance();
        final settingsCubit = SettingsCubit(prefs);
        final draftService = DraftService(prefs);
        final revenueCatService = _FakeRevenueCatService();
        final reviewService = InAppReviewService(prefs: prefs);
        final supportBannerService = SupportBannerService(
          prefs: prefs,
          reviewService: reviewService,
        );
        final connectionCubit = ConnectionCubit(
          BridgeConnectionState.connected,
          bridge.connectionStatus,
        );
        final activeSessionsCubit = ActiveSessionsCubit(
          const [],
          bridge.sessionList,
        );
        final galleryCubit = GalleryCubit(const [], bridge.galleryStream);
        final fileListCubit = FileListCubit(const [], bridge.fileList);
        final projectHistoryCubit = ProjectHistoryCubit(
          const [],
          bridge.projectHistoryStream,
        );
        final workspaceProjectsCubit = WorkspaceProjectsCubit(
          bridge.projectsState,
          bridge.projectsStream,
        );
        final sessionListCubit = SessionListCubit(bridge: bridge);
        final shellKey = GlobalKey<WorkspaceShellScreenState>();
        addTearDown(() async {
          await sessionListCubit.close();
          await workspaceProjectsCubit.close();
          await projectHistoryCubit.close();
          await fileListCubit.close();
          await galleryCubit.close();
          await activeSessionsCubit.close();
          await connectionCubit.close();
          await settingsCubit.close();
          supportBannerService.dispose();
          reviewService.dispose();
          unawaited(revenueCatService.dispose());
          bridge.dispose();
        });

        await tester.pumpWidget(
          MultiRepositoryProvider(
            providers: [
              RepositoryProvider<BridgeService>.value(value: bridge),
              RepositoryProvider<DraftService>.value(value: draftService),
              RepositoryProvider<RevenueCatService>.value(
                value: revenueCatService,
              ),
              RepositoryProvider<SupportBannerService>.value(
                value: supportBannerService,
              ),
            ],
            child: MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionCubit>.value(value: connectionCubit),
                BlocProvider<ActiveSessionsCubit>.value(
                  value: activeSessionsCubit,
                ),
                BlocProvider<GalleryCubit>.value(value: galleryCubit),
                BlocProvider<FileListCubit>.value(value: fileListCubit),
                BlocProvider<ProjectHistoryCubit>.value(
                  value: projectHistoryCubit,
                ),
                BlocProvider<WorkspaceProjectsCubit>.value(
                  value: workspaceProjectsCubit,
                ),
                BlocProvider<SessionListCubit>.value(value: sessionListCubit),
                BlocProvider<SettingsCubit>.value(value: settingsCubit),
              ],
              child: MaterialApp(
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: const [Locale('en')],
                theme: AppTheme.darkTheme.copyWith(
                  platform: TargetPlatform.iOS,
                ),
                home: WorkspaceShellScreen(key: shellKey),
              ),
            ),
          ),
        );
        await pumpUi(tester);

        final initialRequests = bridge.usageRequests;
        await tester.pump(const Duration(minutes: 5));
        expect(bridge.usageRequests, initialRequests + 1);

        shellKey.currentState!.openSetupGuideCenter();
        await pumpUi(tester);
        expect(find.byType(SetupGuideScreen), findsOneWidget);

        // Background pause must NOT reset the open overlay or flash
        // ConnectForm.
        bridge.emitState(
          BridgeConnectionState.disconnected,
          backgroundPaused: true,
        );
        await pumpUi(tester);
        expect(find.byType(SetupGuideScreen), findsOneWidget);
        expect(find.byType(ConnectForm), findsNothing);

        final pausedRequests = bridge.usageRequests;
        await tester.pump(const Duration(minutes: 5));
        expect(bridge.usageRequests, pausedRequests);

        // Returning to foreground (fast reconnect) keeps overlay intact.
        bridge.emitState(
          BridgeConnectionState.reconnecting,
          backgroundPaused: false,
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(SetupGuideScreen), findsOneWidget);
        bridge.emitState(BridgeConnectionState.connected);
        await pumpUi(tester);
        expect(find.byType(SetupGuideScreen), findsOneWidget);

        // Explicit disconnect (backgroundPaused == false) still clears overlay
        // and returns to ConnectForm.
        bridge.emitState(
          BridgeConnectionState.disconnected,
          backgroundPaused: false,
        );
        await pumpUi(tester);
        expect(find.byType(SetupGuideScreen), findsNothing);
        expect(find.byType(ConnectForm), findsOneWidget);
      },
    );
  });
}
