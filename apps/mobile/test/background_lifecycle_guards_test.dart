import 'dart:async';

import 'package:ccpocket/features/chat_session/session_screen_shared.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_state.dart';
import 'package:ccpocket/features/github/state/github_list_cubit.dart';
import 'package:ccpocket/features/github/state/github_run_cubit.dart';
import 'package:ccpocket/features/github/widgets/github_run_detail_sheet.dart';
import 'package:ccpocket/features/github/widgets/github_runs_list.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/main.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/chat_message_handler.dart';
import 'package:ccpocket/services/fcm_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/duo/duo_control_strip.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingGitHubBridge extends BridgeService {
  final _messagesController = StreamController<ServerMessage>.broadcast();
  final _connectionController =
      StreamController<BridgeConnectionState>.broadcast();
  int runsRequests = 0;
  int runDetailRequests = 0;

  @override
  Stream<ServerMessage> get messages => _messagesController.stream;

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      _connectionController.stream;

  @override
  bool get isConnected => true;

  @override
  String requestGitHubRuns({required String projectPath}) {
    runsRequests++;
    final id = 'runs-$runsRequests';
    scheduleMicrotask(() {
      if (_messagesController.isClosed) return;
      _messagesController.add(
        GitHubRunsResultMessage(
          requestId: id,
          projectPath: projectPath,
          repository: 'owner/repo',
          runs: const [
            GitHubWorkflowRunSummary(
              id: 101,
              number: 1,
              workflowName: 'CI',
              displayTitle: 'Build & Test',
              status: 'in_progress',
            ),
          ],
        ),
      );
    });
    return id;
  }

  @override
  String requestGitHubRun({required String projectPath, required int runId}) {
    runDetailRequests++;
    final id = 'run-$runDetailRequests';
    scheduleMicrotask(() {
      if (_messagesController.isClosed) return;
      _messagesController.add(
        GitHubRunResultMessage(
          requestId: id,
          projectPath: projectPath,
          runId: runId,
          run: const GitHubWorkflowRunDetail(
            summary: GitHubWorkflowRunSummary(
              id: 101,
              number: 1,
              workflowName: 'CI',
              displayTitle: 'Build & Test',
              status: 'in_progress',
            ),
          ),
        ),
      );
    });
    return id;
  }

  @override
  void dispose() {
    _messagesController.close();
    _connectionController.close();
    super.dispose();
  }
}

class _LifecycleTrackingBridge extends BridgeService {
  int graceCalls = 0;
  int suspendCalls = 0;
  int resumeCalls = 0;
  int ensureConnectedCalls = 0;
  List<SessionInfo> _fakeSessions = const [];

  @override
  List<SessionInfo> get sessions => _fakeSessions;

  set fakeSessions(List<SessionInfo> value) => _fakeSessions = value;

  @override
  void enterBackgroundGrace() {
    graceCalls++;
    super.enterBackgroundGrace();
  }

  @override
  void suspendForBackground() {
    suspendCalls++;
    super.suspendForBackground();
  }

  @override
  void resumeFromBackground() {
    resumeCalls++;
    super.resumeFromBackground();
  }

  @override
  void ensureConnected() {
    ensureConnectedCalls++;
    super.ensureConnected();
  }
}

void main() {
  group('executeSessionSideEffects haptic background guard', () {
    testWidgets(
      'skips HapticFeedback calls while backgrounded and triggers them in foreground',
      (tester) async {
        final hapticCalls = <Object?>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'HapticFeedback.vibrate') {
              hapticCalls.add(call.arguments);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        final l = lookupAppLocalizations(const Locale('en'));
        final collapse = ValueNotifier<int>(0);
        final controller = TextEditingController();
        addTearDown(collapse.dispose);
        addTearDown(controller.dispose);

        executeSessionSideEffects(
          const {
            ChatSideEffect.heavyHaptic,
            ChatSideEffect.mediumHaptic,
            ChatSideEffect.lightHaptic,
          },
          sessionId: 's1',
          isBackground: true,
          remoteNotificationsReady: true,
          approval: const ApprovalNone(),
          l: l,
          completionNotificationBody: 'done',
          collapseToolResults: collapse,
          planFeedbackController: controller,
          isReadingHistory: () => false,
        );
        await tester.pump();
        expect(hapticCalls, isEmpty);

        executeSessionSideEffects(
          const {
            ChatSideEffect.heavyHaptic,
            ChatSideEffect.mediumHaptic,
            ChatSideEffect.lightHaptic,
          },
          sessionId: 's1',
          isBackground: false,
          remoteNotificationsReady: true,
          approval: const ApprovalNone(),
          l: l,
          completionNotificationBody: 'done',
          collapseToolResults: collapse,
          planFeedbackController: controller,
          isReadingHistory: () => false,
        );
        await tester.pump();
        expect(hapticCalls, hasLength(3));
      },
    );
  });

  group('GitHub polling pauses in background', () {
    testWidgets(
      'GitHubRunsList pauses polling on paused/hidden and refreshes on resumed',
      (tester) async {
        final bridge = _TrackingGitHubBridge();
        final cubit = GitHubListCubit(bridge: bridge, projectPath: '/repo');
        addTearDown(cubit.close);
        addTearDown(bridge.dispose);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        await cubit.refreshRuns();
        await tester.pump();
        expect(bridge.runsRequests, 1);

        await tester.pumpWidget(
          BlocProvider.value(
            value: cubit,
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: GitHubRunsList(
                  projectPath: '/repo',
                  active: true,
                  autoRefreshInterval: Duration(seconds: 5),
                ),
              ),
            ),
          ),
        );

        // Foreground tick polls after 5s.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(bridge.runsRequests, 2);

        // Backgrounding pauses polling completely.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        await tester.pump(const Duration(seconds: 20));
        expect(bridge.runsRequests, 2);

        // Returning to foreground triggers one immediate refresh and resumes polling.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.runsRequests, 3);

        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(bridge.runsRequests, 4);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'GitHubRunDetailSheet pauses polling on paused/hidden and refreshes on resumed',
      (tester) async {
        final bridge = _TrackingGitHubBridge();
        const summary = GitHubWorkflowRunSummary(
          id: 101,
          number: 1,
          workflowName: 'CI',
          displayTitle: 'Build & Test',
          status: 'in_progress',
        );
        final cubit = GitHubRunCubit(
          bridge: bridge,
          projectPath: '/repo',
          summary: summary,
        );
        addTearDown(cubit.close);
        addTearDown(bridge.dispose);
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: cubit,
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: GitHubRunDetailSheet(
                  autoRefreshInterval: Duration(seconds: 5),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(bridge.runDetailRequests, 1);

        // Foreground tick polls after 5s.
        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(bridge.runDetailRequests, 2);

        // Backgrounding pauses polling completely.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        await tester.pump(const Duration(seconds: 20));
        expect(bridge.runDetailRequests, 2);

        // Resuming triggers an immediate refresh and resumes periodic polling.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.runDetailRequests, 3);

        await tester.pump(const Duration(seconds: 5));
        await tester.pump();
        expect(bridge.runDetailRequests, 4);

        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('CcpocketApp centralized background grace timer', () {
    Future<void> pumpApp(
      WidgetTester tester, {
      required _LifecycleTrackingBridge bridge,
      required SettingsCubit settings,
    }) async {
      final fcmService = FcmService();
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: settings),
              BlocProvider(
                create: (_) => ConnectionCubit(
                  BridgeConnectionState.disconnected,
                  bridge.connectionStatus,
                ),
              ),
              BlocProvider(
                create: (_) =>
                    ActiveSessionsCubit(const [], bridge.sessionList),
              ),
              BlocProvider(
                create: (_) =>
                    RecentSessionsCubit(const [], bridge.recentSessionsStream),
              ),
              BlocProvider(
                create: (_) => GalleryCubit(const [], bridge.galleryStream),
              ),
              BlocProvider(
                create: (_) => FileListCubit(const [], bridge.fileList),
              ),
              BlocProvider(
                create: (_) =>
                    ProjectHistoryCubit(const [], bridge.projectHistoryStream),
              ),
              BlocProvider(
                create: (_) => WorkspaceProjectsCubit(
                  bridge.projectsState,
                  bridge.projectsStream,
                ),
              ),
              BlocProvider(
                create: (ctx) =>
                    SessionListCubit(bridge: ctx.read<BridgeService>()),
              ),
            ],
            child: CcpocketApp(fcmService: fcmService),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 4));
    }

    testWidgets(
      'suspends BridgeService after 15s default grace and resumes on return',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _LifecycleTrackingBridge();
        final settings = SettingsCubit(prefs);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          settings.close();
          bridge.dispose();
        });

        await pumpApp(tester, bridge: bridge, settings: settings);

        // Inactive -> resumed (e.g. notification shade) must NOT suspend or reconnect.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump(const Duration(seconds: 20));
        expect(bridge.suspendCalls, 0);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.resumeCalls, 0);

        // Genuine backgrounding suspends after 15s.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(bridge.graceCalls, 1);
        expect(bridge.isBackgroundReconnectBlocked, isTrue);
        await tester.pump(const Duration(seconds: 14));
        expect(bridge.suspendCalls, 0);

        await tester.pump(const Duration(seconds: 1));
        expect(bridge.suspendCalls, 1);

        // Returning to foreground resumes BridgeService.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.resumeCalls, 1);
        expect(bridge.isBackgroundReconnectBlocked, isFalse);
      },
    );

    testWidgets(
      'blocks reconnects immediately on hidden/paused and resumes when returning before grace expires',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _LifecycleTrackingBridge();
        final settings = SettingsCubit(prefs);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          settings.close();
          bridge.dispose();
        });

        await pumpApp(tester, bridge: bridge, settings: settings);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(bridge.graceCalls, 1);
        expect(bridge.suspendCalls, 0);
        expect(bridge.isBackgroundReconnectBlocked, isTrue);

        // Return after 5s (before 15s grace expires): never suspended, but
        // resumeFromBackground unblocks reconnects and checks connectivity.
        await tester.pump(const Duration(seconds: 5));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.suspendCalls, 0);
        expect(bridge.resumeCalls, 1);
        expect(bridge.isBackgroundReconnectBlocked, isFalse);
      },
    );

    testWidgets(
      'uses 45s grace when FCM is not ready and a session is actively running',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _LifecycleTrackingBridge()
          ..fakeSessions = [
            SessionInfo(
              id: 'run-1',
              provider: 'claude',
              projectPath: '/tmp/repo',
              status: 'running',
              createdAt: '2026-12-07T00:00:00Z',
              lastActivityAt: '2026-12-07T00:00:01Z',
            ),
          ];
        final settings = SettingsCubit(prefs);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          settings.close();
          bridge.dispose();
        });

        await pumpApp(tester, bridge: bridge, settings: settings);
        expect(settings.state.fcmReady, isFalse);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 15));
        expect(bridge.suspendCalls, 0);

        await tester.pump(const Duration(seconds: 29));
        expect(bridge.suspendCalls, 0);

        await tester.pump(const Duration(seconds: 1));
        expect(bridge.suspendCalls, 1);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(bridge.resumeCalls, 1);
      },
    );

    testWidgets(
      'preserves DuoStripHost and Router state across textScale 1.0 -> 1.2 -> 1.0',
      (tester) async {
        final previousPlatform = debugDefaultTargetPlatformOverride;
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final bridge = _LifecycleTrackingBridge();
        final settings = SettingsCubit(prefs);
        addTearDown(() {
          debugDefaultTargetPlatformOverride = previousPlatform;
          settings.close();
          bridge.dispose();
        });

        await pumpApp(tester, bridge: bridge, settings: settings);
        final initialHostState = tester.state(find.byType(DuoStripHost));
        final initialNavigatorState = tester.state(
          find.byType(Navigator).first,
        );

        settings.setTextScale(1.2);
        await tester.pump();
        expect(
          identical(tester.state(find.byType(DuoStripHost)), initialHostState),
          isTrue,
        );
        expect(
          identical(
            tester.state(find.byType(Navigator).first),
            initialNavigatorState,
          ),
          isTrue,
        );

        settings.setTextScale(1.0);
        await tester.pump();
        expect(
          identical(tester.state(find.byType(DuoStripHost)), initialHostState),
          isTrue,
        );
        expect(
          identical(
            tester.state(find.byType(Navigator).first),
            initialNavigatorState,
          ),
          isTrue,
        );
      },
    );
  });
}
