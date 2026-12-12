import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/git/state/git_status_cubit.dart';
import 'package:ccpocket/features/git/state/git_view_cache_service.dart';
import 'package:ccpocket/features/github/state/github_view_cache_service.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/session_list/workspace_shell_screen.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/terminal/terminal_screen.dart';
import 'package:ccpocket/features/workspace/state/workspace_destination.dart';
import 'package:ccpocket/features/workspace/state/workspace_navigation_cubit.dart';
import 'package:ccpocket/features/workspace/workspace_layout_metrics.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/protocol_version.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/providers/machine_manager_cubit.dart';
import 'package:ccpocket/services/app_icon_service.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/desktop_menu_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/in_app_review_service.dart';
import 'package:ccpocket/services/machine_manager_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/services/support_banner_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestTerminalBridgeService extends BridgeService {
  final _connectionController =
      StreamController<BridgeConnectionState>.broadcast();
  final _messageController = StreamController<ServerMessage>.broadcast();
  final _activeSessionsController =
      StreamController<List<SessionInfo>>.broadcast();
  final _stoppedSessionsController = StreamController<String>.broadcast();
  final _recentSessionsController =
      StreamController<List<RecentSession>>.broadcast();
  final _galleryController = StreamController<List<GalleryImage>>.broadcast();
  final _projectHistoryController = StreamController<List<String>>.broadcast();
  final _fileListController = StreamController<List<String>>.broadcast();

  BridgeConnectionState _state;
  List<SessionInfo> _sessions = const [];
  final List<Map<String, dynamic>> sentPayloads = [];
  int sessionListRequests = 0;
  int _nextTerminalId = 1;

  _TestTerminalBridgeService({
    BridgeConnectionState initialState = BridgeConnectionState.connected,
  }) : _state = initialState;

  @override
  final String? lastUrl = 'ws://127.0.0.1:8765';

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      _connectionController.stream;

  @override
  Stream<ServerMessage> get messages => _messageController.stream;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) => messages;

  @override
  Stream<List<SessionInfo>> get sessionList => _activeSessionsController.stream;

  @override
  Stream<String> get stoppedSessions => _stoppedSessionsController.stream;

  @override
  Stream<List<RecentSession>> get recentSessionsStream =>
      _recentSessionsController.stream;

  @override
  Stream<List<GalleryImage>> get galleryStream => _galleryController.stream;

  @override
  Stream<List<String>> get projectHistoryStream =>
      _projectHistoryController.stream;

  @override
  Stream<List<String>> get fileList => _fileListController.stream;

  @override
  bool get isConnected => _state == BridgeConnectionState.connected;

  @override
  bool get supportsTerminal => true;

  @override
  ProtocolCompatibility? get protocolCompatibility =>
      ProtocolCompatibility.forBridge(
        minimumProtocolVersion: 1,
        protocolVersion: 1,
      );

  @override
  List<SessionInfo> get sessions => _sessions;

  @override
  String? get httpBaseUrl => 'http://127.0.0.1:8765';

  @override
  bool get recentSessionsHasMore => false;

  @override
  String? get currentProjectFilter => null;

  void emitSessions(List<SessionInfo> next) {
    _sessions = next;
    _activeSessionsController.add(next);
  }

  @override
  void requestSessionList() {
    sessionListRequests++;
  }

  @override
  void requestProjectHistory() {}

  @override
  void requestRecentSessions({int? limit, int? offset, String? projectPath}) {}

  @override
  void switchFilter({
    String? projectPath,
    String? provider,
    bool? namedOnly,
    String? searchQuery,
    int pageSize = 20,
    RecentSessionsExtraFilters extraFilters = RecentSessionsExtraFilters.none,
  }) {}

  @override
  void requestGallery({String? projectPath, String? sessionId}) {
    _galleryController.add(const []);
  }

  @override
  void requestSessionHistory(String sessionId) {}

  @override
  void requestFileList(String projectPath) {}

  @override
  void requestUsage({bool refreshAntigravity = false}) {}

  @override
  void interrupt(
    String sessionId, {
    bool retract = false,
    InterruptTarget? target,
  }) {}

  @override
  void send(ClientMessage message) {
    final json = jsonDecode(message.toJson()) as Map<String, dynamic>;
    sentPayloads.add(json);
    final type = json['type'] as String?;
    final requestId = json['requestId'] as String?;
    if (type == 'terminal_list' && requestId != null) {
      scheduleMicrotask(() {
        if (!_messageController.isClosed) {
          _messageController.add(
            TerminalListResultMessage(
              requestId: requestId,
              terminals: const [],
            ),
          );
        }
      });
    } else if (type == 'terminal_open' && requestId != null) {
      final id = 'term-${_nextTerminalId++}';
      final cwd = (json['projectPath'] as String?) ?? '/Users/dev/project-a';
      final sessionId = json['sessionId'] as String?;
      final cols = (json['cols'] as int?) ?? 80;
      final rows = (json['rows'] as int?) ?? 24;
      scheduleMicrotask(() {
        if (!_messageController.isClosed) {
          _messageController.add(
            TerminalOpenResultMessage(
              requestId: requestId,
              terminal: TerminalSummary(
                terminalId: id,
                cwd: cwd,
                sessionId: sessionId,
                shell: '/bin/zsh',
                title: 'zsh',
                cols: cols,
                rows: rows,
                createdAt: '2026-12-06T00:00:00Z',
                exited: false,
              ),
            ),
          );
        }
      });
    } else if (type == 'terminal_close' && requestId != null) {
      final id = (json['terminalId'] as String?) ?? '';
      scheduleMicrotask(() {
        if (!_messageController.isClosed) {
          _messageController.add(
            TerminalCloseResultMessage(requestId: requestId, terminalId: id),
          );
        }
      });
    }
  }

  @override
  void disconnect() {
    _state = BridgeConnectionState.disconnected;
    _connectionController.add(_state);
  }

  @override
  void dispose() {
    _connectionController.close();
    _messageController.close();
    _activeSessionsController.close();
    _stoppedSessionsController.close();
    _recentSessionsController.close();
    _galleryController.close();
    _projectHistoryController.close();
    _fileListController.close();
  }
}

class _FakeRevenueCatService extends RevenueCatService {
  _FakeRevenueCatService()
    : super(publicApiKey: '', platform: TargetPlatform.macOS) {
    supporterState.value = const SupporterState.inactive();
    catalogState.value = const SupportCatalogState.unavailable();
  }
}

class _BottomPaneHarness {
  _BottomPaneHarness({
    required this.bridge,
    required this.shellKey,
    required this.menuUpdates,
    required this.channel,
  });

  final _TestTerminalBridgeService bridge;
  final GlobalKey<WorkspaceShellScreenState> shellKey;
  final List<Map<String, dynamic>> menuUpdates;
  final MethodChannel channel;

  Future<void> triggerNativeMenuAction(
    WidgetTester tester,
    DesktopMenuAction action,
  ) async {
    const codec = StandardMethodCodec();
    final encoded = codec.encodeMethodCall(
      MethodCall('onMenuAction', {'action': action.wireName}),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      encoded,
      (_) {},
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<_BottomPaneHarness> _pumpWorkspace(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.macOS,
  Size surfaceSize = const Size(1280, 800),
  List<SessionInfo> initialSessions = const [],
  WorkspaceSessionSelection? initialSession,
  Map<String, Object> initialPrefs = const {},
}) async {
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);

  SharedPreferences.setMockInitialValues(initialPrefs);
  FlutterSecureStorage.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();

  await tester.binding.setSurfaceSize(surfaceSize);
  addTearDown(() => tester.binding.setSurfaceSize(null));

  final bridge = _TestTerminalBridgeService();
  bridge.emitSessions(initialSessions);
  addTearDown(bridge.dispose);

  final machineManagerService = MachineManagerService(
    prefs,
    const FlutterSecureStorage(),
  );
  addTearDown(machineManagerService.dispose);
  final machineManagerCubit = MachineManagerCubit(
    machineManagerService,
    null,
    refreshLatestBridgeVersionOnInit: false,
  );
  addTearDown(machineManagerCubit.close);

  final settingsCubit = SettingsCubit(
    prefs,
    bridgeService: bridge,
    machineManager: machineManagerService,
    appIconService: AppIconService(),
  );
  addTearDown(settingsCubit.close);

  final draftService = DraftService(prefs);
  final reviewService = InAppReviewService(prefs: prefs);
  final supportBannerService = SupportBannerService(
    prefs: prefs,
    reviewService: reviewService,
  );
  final revenueCatService = _FakeRevenueCatService();
  final gitStatusCubit = GitStatusCubit(bridge: bridge);
  final gitViewCacheService = GitViewCacheService(
    bridge: bridge,
    gitStatusCubit: gitStatusCubit,
  );
  final githubViewCacheService = GitHubViewCacheService(bridge: bridge);
  final sessionListCubit = SessionListCubit(bridge: bridge);

  addTearDown(() async {
    await gitViewCacheService.dispose();
    await githubViewCacheService.dispose();
    await gitStatusCubit.close();
    await sessionListCubit.close();
    await revenueCatService.dispose();
    reviewService.dispose();
  });

  final menuUpdates = <Map<String, dynamic>>[];
  final channel = MethodChannel(
    'ccpocket/app_menu_bottom_pane_${DateTime.now().microsecondsSinceEpoch}',
  );
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    if (call.method == 'updateMenuState') {
      menuUpdates.add(Map<String, dynamic>.from(call.arguments as Map));
    }
    return null;
  });
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    );
  });

  final menuService = DesktopMenuService(
    channel: channel,
    isSupported: () => platform == TargetPlatform.macOS,
  );
  addTearDown(menuService.dispose);

  final shellKey = GlobalKey<WorkspaceShellScreenState>();

  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<BridgeService>.value(value: bridge),
        RepositoryProvider<DraftService>.value(value: draftService),
        RepositoryProvider<InAppReviewService>.value(value: reviewService),
        RepositoryProvider<RevenueCatService>.value(value: revenueCatService),
        RepositoryProvider<GitViewCacheService>.value(
          value: gitViewCacheService,
        ),
        RepositoryProvider<MachineManagerService>.value(
          value: machineManagerService,
        ),
        RepositoryProvider<GitHubViewCacheService>.value(
          value: githubViewCacheService,
        ),
        RepositoryProvider<SupportBannerService>.value(
          value: supportBannerService,
        ),
        RepositoryProvider<PromptHistoryService>.value(
          value: PromptHistoryService(DatabaseService()),
        ),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<MachineManagerCubit>.value(value: machineManagerCubit),
          BlocProvider(
            create: (_) => ConnectionCubit(
              BridgeConnectionState.connected,
              bridge.connectionStatus,
            ),
          ),
          BlocProvider(
            create: (_) =>
                ActiveSessionsCubit(initialSessions, bridge.sessionList),
          ),
          BlocProvider(
            create: (_) =>
                RecentSessionsCubit(const [], bridge.recentSessionsStream),
          ),
          BlocProvider(
            create: (_) => GalleryCubit(const [], bridge.galleryStream),
          ),
          BlocProvider(create: (_) => FileListCubit(const [], bridge.fileList)),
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
          BlocProvider<GitStatusCubit>.value(value: gitStatusCubit),
          BlocProvider<SessionListCubit>.value(value: sessionListCubit),
          BlocProvider<SettingsCubit>.value(value: settingsCubit),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme.copyWith(platform: platform),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WorkspaceShellScreen(
            key: shellKey,
            initialSession: initialSession,
            desktopMenuService: menuService,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));

  return _BottomPaneHarness(
    bridge: bridge,
    shellKey: shellKey,
    menuUpdates: menuUpdates,
    channel: channel,
  );
}

SessionInfo _makeSession({
  required String id,
  String provider = 'claude',
  String projectPath = '/Users/dev/project-a',
}) {
  return SessionInfo(
    id: id,
    provider: provider,
    projectPath: projectPath,
    name: 'Session $id',
    status: 'idle',
    createdAt: '2026-12-06T00:00:00Z',
    lastActivityAt: '2026-12-06T00:01:00Z',
  );
}

void main() {
  group('WorkspaceNavigationCubit terminal pane state', () {
    test('opens, brings to front, toggles, and closes terminal pane', () {
      final cubit = WorkspaceNavigationCubit();
      addTearDown(cubit.close);

      expect(cubit.state.terminal, isNull);
      expect(cubit.state.terminalEntry, 0);
      expect(cubit.state.terminalInFront, isFalse);

      cubit.openTerminalPane(projectPath: '/repo', sessionId: 's1');
      expect(
        cubit.state.terminal,
        const WorkspaceTerminalPaneData(projectPath: '/repo', sessionId: 's1'),
      );
      expect(cubit.state.terminalEntry, 1);
      expect(cubit.state.terminalInFront, isTrue);

      // Re-opening while already open preserves terminalEntry so the mounted
      // TerminalScreen & PTY survive.
      cubit.openTerminalPane(projectPath: '/repo2', sessionId: 's2');
      expect(cubit.state.terminalEntry, 1);
      expect(cubit.state.terminal?.projectPath, '/repo2');
      expect(cubit.state.terminalInFront, isTrue);

      // Switching sessions preserves the open terminal while bringing center forward.
      cubit.selectSession(const WorkspaceSessionSelection(sessionId: 's3'));
      expect(cubit.state.terminal, isNotNull);
      expect(cubit.state.terminalEntry, 1);
      expect(cubit.state.centerInFront, isTrue);
      expect(cubit.state.terminalInFront, isFalse);

      cubit.bringTerminalToFront();
      expect(cubit.state.terminalInFront, isTrue);

      // Toggle closes the open terminal.
      cubit.toggleTerminalPane();
      expect(cubit.state.terminal, isNull);
      expect(cubit.state.terminalInFront, isFalse);

      // Re-opening after close increments terminalEntry.
      cubit.toggleTerminalPane(projectPath: '/repo3');
      expect(cubit.state.terminalEntry, 2);
      expect(cubit.state.terminal?.projectPath, '/repo3');
      expect(cubit.state.terminalInFront, isTrue);
    });

    test('late removal of stale terminal entry does not close successor', () {
      final cubit = WorkspaceNavigationCubit();
      addTearDown(cubit.close);

      cubit.openTerminalPane(projectPath: '/a');
      final firstEntry = cubit.state.terminalEntry;
      cubit.closeTerminalPane();
      cubit.openTerminalPane(projectPath: '/b');

      cubit.closeTerminalPane(entry: firstEntry);
      expect(cubit.state.terminal?.projectPath, '/b');

      cubit.reset();
      expect(cubit.state.terminal, isNull);
      expect(cubit.state.terminalInFront, isFalse);
      expect(cubit.state.terminalEntry, 2);
    });

    test('compact foreground tracking restores previous pane on close', () {
      final cubit = WorkspaceNavigationCubit();
      addTearDown(cubit.close);

      cubit.selectSession(const WorkspaceSessionSelection(sessionId: 's1'));
      cubit.openTool(const GalleryToolPaneData(sessionId: 's1'));
      expect(cubit.state.centerInFront, isFalse);
      expect(cubit.state.terminalInFront, isFalse);

      cubit.openTerminalPane(projectPath: '/repo', sessionId: 's1');
      expect(cubit.state.terminalInFront, isTrue);
      expect(cubit.state.centerInFront, isFalse);

      cubit.closeTerminalPane();
      expect(cubit.state.terminalInFront, isFalse);
      expect(cubit.state.centerInFront, isFalse);
      expect(cubit.state.tool, isNotNull);
    });
  });

  group('Workspace bottom pane layout & resizing', () {
    testWidgets(
      'positions bottom terminal below center while keeping right tool pane full height',
      (tester) async {
        final session = _makeSession(id: 'sess-1');
        final harness = await _pumpWorkspace(
          tester,
          surfaceSize: const Size(1280, 800),
          initialSessions: [session],
          initialSession: WorkspaceSessionSelection(
            sessionId: session.id,
            projectPath: session.projectPath,
            provider: Provider.claude,
          ),
        );

        harness.shellKey.currentState!.openGitPane(
          projectPath: session.projectPath,
          sessionId: session.id,
        );
        harness.shellKey.currentState!.openTerminalPane(
          projectPath: session.projectPath,
          sessionId: session.id,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final centerRect = tester.getRect(
          find.byKey(const ValueKey('workspace_center_slot')),
        );
        final bottomRect = tester.getRect(
          find.byKey(const ValueKey('workspace_bottom_slot')),
        );
        final toolRect = tester.getRect(
          find.byKey(const ValueKey('workspace_tool_slot')),
        );

        // Right tool pane stays full height (800).
        expect(toolRect.top, 0);
        expect(toolRect.bottom, 800);
        expect(toolRect.height, 800);

        // Bottom terminal sits directly below center with identical horizontal bounds.
        expect(bottomRect.left, centerRect.left);
        expect(bottomRect.width, centerRect.width);
        expect(bottomRect.height, kWorkspaceDefaultBottomPaneHeight);
        expect(bottomRect.bottom, 800);
        expect(
          centerRect.height,
          800 - kWorkspaceDefaultBottomPaneHeight - kWorkspacePaneDividerWidth,
        );
        expect(
          find.byKey(const ValueKey('terminal_embedded_pane')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'horizontal resize handle drags, clamps, persists, and supports semantic steps',
      (tester) async {
        final harness = await _pumpWorkspace(
          tester,
          surfaceSize: const Size(1280, 800),
          initialPrefs: {'workspace_bottom_pane_height': 300.0},
        );

        harness.shellKey.currentState!.openTerminalPane(
          projectPath: '/Users/dev/project-a',
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Restores persisted height (300).
        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace_bottom_slot')))
              .height,
          300.0,
        );

        final handleFinder = find.byKey(
          const ValueKey('workspace_bottom_resize_handle'),
        );
        expect(handleFinder, findsOneWidget);

        // Drag upward by 60px -> height increases to 360.
        final gesture = await tester.startGesture(
          tester.getCenter(handleFinder),
        );
        await gesture.moveBy(const Offset(0, -60));
        await tester.pump();
        await gesture.up();
        await tester.pump();

        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace_bottom_slot')))
              .height,
          360.0,
        );
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getDouble('workspace_bottom_pane_height'), 360.0);

        // Semantic increase step (+48px) -> 408.
        final semanticsHandle = tester.ensureSemantics();
        try {
          await tester.pump();
          final semanticsFinder = find.descendant(
            of: handleFinder,
            matching: find.byType(Semantics),
          );
          final node = tester.getSemantics(semanticsFinder);
          tester
              .renderObject(semanticsFinder)
              .owner!
              .semanticsOwner!
              .performAction(node.id, SemanticsAction.increase);
          await tester.pump();
        } finally {
          semanticsHandle.dispose();
        }

        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace_bottom_slot')))
              .height,
          408.0,
        );
        expect(prefs.getDouble('workspace_bottom_pane_height'), 408.0);

        // Clamping: cannot shrink below kWorkspaceMinBottomPaneHeight (160).
        harness.shellKey.currentState!.resizeBottomPane(40, 800, persist: true);
        await tester.pump();
        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace_bottom_slot')))
              .height,
          kWorkspaceMinBottomPaneHeight,
        );

        // Clamping: preserves kWorkspaceMinCenterHeightWithBottom (220).
        harness.shellKey.currentState!.resizeBottomPane(
          750,
          800,
          persist: true,
        );
        await tester.pump();
        expect(
          tester
              .getRect(find.byKey(const ValueKey('workspace_bottom_slot')))
              .height,
          800 -
              kWorkspacePaneDividerWidth -
              kWorkspaceMinCenterHeightWithBottom,
        );
      },
    );
  });

  group('Adaptive breakpoint crossing & compact mode', () {
    testWidgets(
      'preserves mounted TerminalScreen State across compact/multi-pane transitions',
      (tester) async {
        final session = _makeSession(id: 'sess-adapt');
        final harness = await _pumpWorkspace(
          tester,
          surfaceSize: const Size(1280, 800),
          initialSessions: [session],
          initialSession: WorkspaceSessionSelection(
            sessionId: session.id,
            projectPath: session.projectPath,
            provider: Provider.claude,
          ),
        );

        harness.shellKey.currentState!.openTerminalPane(
          projectPath: session.projectPath,
          sessionId: session.id,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final wideState = tester.state(find.byType(TerminalScreen));
        expect(
          find.byKey(const ValueKey('terminal_embedded_pane')),
          findsOneWidget,
        );

        // Shrink across breakpoint into compact mode.
        await tester.binding.setSurfaceSize(const Size(430, 800));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(harness.shellKey.currentState!.isSinglePane, isTrue);
        expect(tester.state(find.byType(TerminalScreen)), same(wideState));
        expect(find.byKey(const ValueKey('terminal_scaffold')), findsOneWidget);
        expect(
          tester.getRect(find.byKey(const ValueKey('workspace_bottom_slot'))),
          const Rect.fromLTWH(0, 0, 430, 800),
        );

        // Expand back to multi-pane.
        await tester.binding.setSurfaceSize(const Size(1280, 800));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(harness.shellKey.currentState!.isSinglePane, isFalse);
        expect(tester.state(find.byType(TerminalScreen)), same(wideState));
        expect(
          find.byKey(const ValueKey('terminal_embedded_pane')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'compact Back closes terminal before returning to active chat session',
      (tester) async {
        final session = _makeSession(id: 'sess-compact');
        final harness = await _pumpWorkspace(
          tester,
          platform: TargetPlatform.iOS,
          surfaceSize: const Size(430, 800),
          initialSessions: [session],
          initialSession: WorkspaceSessionSelection(
            sessionId: session.id,
            projectPath: session.projectPath,
            provider: Provider.claude,
          ),
        );

        expect(
          find.byKey(const ValueKey('appbar_terminal_button')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('session_overflow_menu')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('menu_remote_terminal')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);
        expect(harness.shellKey.currentState!.isLeftPaneVisible, isFalse);
        expect(find.byType(TerminalScreen), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isFalse);
        expect(harness.shellKey.currentState!.selectedSession, isNotNull);
      },
    );

    testWidgets(
      'compact toggle brings a terminal hidden behind the chat forward',
      (tester) async {
        final session = _makeSession(id: 'sess-hidden');
        final selection = WorkspaceSessionSelection(
          sessionId: session.id,
          projectPath: session.projectPath,
          provider: Provider.claude,
        );
        final harness = await _pumpWorkspace(
          tester,
          platform: TargetPlatform.iOS,
          surfaceSize: const Size(430, 800),
          initialSessions: [session],
          initialSession: selection,
        );
        final shell = harness.shellKey.currentState!;

        shell.toggleTerminalPane();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shell.isTerminalPaneShown, isTrue);

        // Selecting the session (as a notification tap does) puts the chat in
        // front and leaves the terminal open behind it.
        shell.selectSession(selection);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shell.isTerminalPaneOpen, isTrue);
        expect(shell.isTerminalPaneShown, isFalse);

        shell.toggleTerminalPane();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shell.isTerminalPaneOpen, isTrue);
        expect(shell.isTerminalPaneShown, isTrue);

        shell.toggleTerminalPane();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(shell.isTerminalPaneOpen, isFalse);
      },
    );
  });

  group('Entry points, desktop shortcuts & conflict guard', () {
    testWidgets(
      'Claude and Codex session screens expose remote terminal in overflow menu instead of AppBar',
      (tester) async {
        final claudeSession = _makeSession(id: 'claude-1', provider: 'claude');
        final codexSession = _makeSession(id: 'codex-1', provider: 'codex');
        final harness = await _pumpWorkspace(
          tester,
          surfaceSize: const Size(1280, 800),
          initialSessions: [claudeSession, codexSession],
          initialSession: WorkspaceSessionSelection(
            sessionId: claudeSession.id,
            projectPath: claudeSession.projectPath,
            provider: Provider.claude,
          ),
        );

        Future<void> tapTerminalMenuItem({required bool expectChecked}) async {
          expect(
            find.byKey(const ValueKey('appbar_terminal_button')),
            findsNothing,
          );
          await tester.tap(find.byKey(const ValueKey('session_overflow_menu')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          final menuItem = find.byKey(const ValueKey('menu_remote_terminal'));
          expect(menuItem, findsOneWidget);
          expect(
            find.descendant(of: menuItem, matching: find.byIcon(Icons.check)),
            expectChecked ? findsOneWidget : findsNothing,
          );
          await tester.tap(menuItem);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        }

        await tapTerminalMenuItem(expectChecked: false);
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);
        expect(
          harness.shellKey.currentState!.terminalPane?.sessionId,
          'claude-1',
        );

        // Selecting again from the overflow menu toggles closed.
        await tapTerminalMenuItem(expectChecked: true);
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isFalse);

        // Switch to Codex session and verify the overflow menu item works there too.
        harness.shellKey.currentState!.selectSession(
          WorkspaceSessionSelection(
            sessionId: codexSession.id,
            projectPath: codexSession.projectPath,
            provider: Provider.codex,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        await tapTerminalMenuItem(expectChecked: false);
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);
        expect(
          harness.shellKey.currentState!.terminalPane?.sessionId,
          'codex-1',
        );
      },
    );

    testWidgets(
      'macOS native menu toggles terminal, syncs menu state, and closeActive closes terminal before session',
      (tester) async {
        final session = _makeSession(id: 'sess-mac');
        final harness = await _pumpWorkspace(
          tester,
          platform: TargetPlatform.macOS,
          surfaceSize: const Size(1280, 800),
          initialSessions: [session],
          initialSession: WorkspaceSessionSelection(
            sessionId: session.id,
            projectPath: session.projectPath,
            provider: Provider.claude,
          ),
        );

        await harness.triggerNativeMenuAction(
          tester,
          DesktopMenuAction.toggleTerminalPane,
        );
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);

        final lastItems = Map<String, dynamic>.from(
          harness.menuUpdates.last['items'] as Map,
        );
        expect((lastItems['toggleTerminalPane'] as Map)['enabled'], isTrue);
        expect((lastItems['toggleTerminalPane'] as Map)['checked'], isTrue);

        // closeActive closes terminal first, keeping the chat session open.
        await harness.triggerNativeMenuAction(
          tester,
          DesktopMenuAction.closeActive,
        );
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isFalse);
        expect(harness.shellKey.currentState!.selectedSession, isNotNull);
      },
    );

    testWidgets(
      'Linux Ctrl+J toggles terminal and shortcut conflict guard bypasses Ctrl+W/R/N while focused',
      (tester) async {
        final session = _makeSession(id: 'sess-linux');
        final harness = await _pumpWorkspace(
          tester,
          platform: TargetPlatform.linux,
          surfaceSize: const Size(1280, 800),
          initialSessions: [session],
          initialSession: WorkspaceSessionSelection(
            sessionId: session.id,
            projectPath: session.projectPath,
            provider: Provider.claude,
          ),
        );

        // Ctrl+J opens terminal.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);

        // Tap inside TerminalViewPane to focus the terminal.
        await tester.tap(find.byKey(const ValueKey('terminal_view_pane')));
        await tester.pump();
        expect(harness.shellKey.currentState!.isTerminalFocused, isTrue);

        final requestsBefore = harness.bridge.sessionListRequests;

        // Conflicting Ctrl+W, Ctrl+R, Ctrl+\, Ctrl+N must NOT fire app
        // shortcuts while focused.
        for (final key in [
          LogicalKeyboardKey.keyW,
          LogicalKeyboardKey.keyR,
          LogicalKeyboardKey.backslash,
          LogicalKeyboardKey.keyN,
        ]) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyDownEvent(key);
          await tester.sendKeyUpEvent(key);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pump();
        }
        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isTrue);
        expect(harness.shellKey.currentState!.selectedSession, isNotNull);
        expect(harness.shellKey.currentState!.isSidebarCollapsed, isFalse);
        expect(harness.bridge.sessionListRequests, requestsBefore);

        // Ctrl+J STILL toggles the terminal closed while focused.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(harness.shellKey.currentState!.isTerminalPaneOpen, isFalse);
        expect(harness.shellKey.currentState!.isTerminalFocused, isFalse);

        // Now that terminal is closed, Ctrl+R and Ctrl+\ work normally again.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(harness.bridge.sessionListRequests, greaterThan(requestsBefore));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.backslash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.backslash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(harness.shellKey.currentState!.isSidebarCollapsed, isTrue);
      },
    );
  });
}
