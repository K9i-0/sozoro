import 'dart:async';

import 'package:ccpocket/features/bots/bot_icon.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/bots/state/bot_state.dart';
import 'package:ccpocket/features/settings/models/settings_catalog.dart';
import 'package:ccpocket/features/settings/sections/agents_settings_section.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';

import 'package:ccpocket/features/session_list/state/recent_session_filters.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/features/session_list/state/session_list_state.dart';
import 'package:ccpocket/features/session_list/widgets/home_content.dart';
import 'package:ccpocket/features/session_list/widgets/running_sessions_header.dart';
import 'package:ccpocket/features/session_list/widgets/session_filter_bar.dart';
import 'package:ccpocket/features/session_list/widgets/session_list_loading_view.dart';
import 'package:ccpocket/features/session_list/widgets/worker_group.dart';
import 'package:ccpocket/features/session_list/widgets/worker_visibility.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/offline_pending_action.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/in_app_review_service.dart';
import 'package:ccpocket/services/revenuecat_service.dart';
import 'package:ccpocket/services/support_banner_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/provider_style.dart';
import 'package:ccpocket/widgets/session_card/status_dot.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Minimal mock for BridgeService that satisfies SessionListCubit.
class _MockBridgeService extends BridgeService {
  @override
  String? get lastUrl => 'ws://example.test:8766';

  final _recentSessionsController =
      StreamController<List<RecentSession>>.broadcast();
  final _projectHistoryController = StreamController<List<String>>.broadcast();

  @override
  Stream<List<RecentSession>> get recentSessionsStream =>
      _recentSessionsController.stream;

  @override
  Stream<List<String>> get projectHistoryStream =>
      _projectHistoryController.stream;

  @override
  bool get recentSessionsHasMore => false;

  @override
  String? get currentProjectFilter => null;

  @override
  void switchProjectFilter(String? projectPath, {int pageSize = 20}) {}

  @override
  void requestSessionList() {}

  @override
  void requestRecentSessions({int? limit, int? offset, String? projectPath}) {}

  @override
  void requestProjectHistory() {}

  @override
  void send(ClientMessage message) {}

  @override
  void dispose() {
    _recentSessionsController.close();
    _projectHistoryController.close();
  }
}

class _FakeBotCubit extends Cubit<BotState> implements BotCubit {
  _FakeBotCubit(super.initialState);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RecentSession _session({
  required String id,
  String projectPath = '/home/user/project-a',
  SessionWorkspaceInfo? workspace,
  String modified = '2025-01-01T00:00:00Z',
  String? lastPrompt,
  RecentSessionSearchMatch? searchMatch,
}) {
  return RecentSession(
    sessionId: id,
    firstPrompt: 'test prompt for $id',
    lastPrompt: lastPrompt,
    created: '2025-01-01T00:00:00Z',
    modified: modified,
    gitBranch: 'main',
    projectPath: projectPath,
    workspace: workspace,
    isSidechain: false,
    searchMatch: searchMatch,
  );
}

SessionInfo _runningSession({
  required String id,
  String projectPath = '/home/user/project-a',
  String status = 'running',
  String? projectId,
  String? projectName,
  String? claudeSessionId,
}) {
  return SessionInfo.fromJson({
    'id': id,
    'claudeSessionId': ?claudeSessionId,
    'projectPath': projectPath,
    'status': status,
    'createdAt': '2025-01-01T12:00:00Z',
    'lastActivityAt': '2025-01-01T12:00:00Z',
    'gitBranch': 'main',
    'lastMessage': 'Working on something',
    'messageCount': 1,
    if (projectId != null)
      'workspace': {
        'kind': 'project',
        'projectId': projectId,
        'projectName': projectName,
        'rootPaths': [projectPath],
      },
  });
}

Widget _buildHomeContent({
  List<SessionInfo> sessions = const [],
  List<OfflinePendingAction> offlinePendingActions = const [],
  List<RecentSession> recentSessions = const [],
  List<WorkspaceProject> workspaceProjects = const [],
  Set<String> accumulatedProjectPaths = const {},
  Set<String> pinnedProjectPaths = const {},
  Set<String> pinnedSessionKeys = const {},
  bool prioritizePinnedRecentSessions = true,
  bool prioritizePinnedRunningSessions = false,
  String searchQuery = '',
  RecentSessionFilters filters = const RecentSessionFilters(),
  bool supportsAdvancedFilters = false,
  Set<String> exhaustedProjectPaths = const {},
  Map<String, int> projectSessionDisplayLimits = const {},
  String? currentProjectFilter,
  bool hasMoreSessions = false,
  bool isInitialLoading = false,
  bool showMacOSNativeAppBanner = false,
  List<UsageInfo>? usageOverride,
  VoidCallback? onOpenUsageSettings,
  VoidCallback? onDismissMacOSNativeAppBanner,
  ValueChanged<String?>? onSelectProject,
  ValueChanged<String>? onLoadMoreProject,
  void Function(String, String, {bool clearContext})? onApprove,
  ValueChanged<String>? onTapRunning,
  Set<String> unseenSessionIds = const {},
  BotCubit? botCubit,
  required SessionListCubit cubit,
  required DraftService draftService,
  required RevenueCatService revenueCatService,
  required SupportBannerService supportBannerService,
}) {
  return MultiRepositoryProvider(
    providers: [
      RepositoryProvider<DraftService>.value(value: draftService),
      RepositoryProvider<RevenueCatService>.value(value: revenueCatService),
      RepositoryProvider<SupportBannerService>.value(
        value: supportBannerService,
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      theme: AppTheme.darkTheme,
      home: Scaffold(
        body: MultiBlocProvider(
          providers: [
            BlocProvider<SessionListCubit>.value(value: cubit),
            if (botCubit != null) BlocProvider<BotCubit>.value(value: botCubit),
          ],
          child: HomeContent(
            connectionState: BridgeConnectionState.connected,
            sessions: sessions,
            unseenSessionIds: unseenSessionIds,
            offlinePendingActions: offlinePendingActions,
            recentSessions: recentSessions,
            workspaceProjects: workspaceProjects,
            accumulatedProjectPaths: accumulatedProjectPaths,
            pinnedProjectPaths: pinnedProjectPaths,
            pinnedSessionKeys: pinnedSessionKeys,
            prioritizePinnedRecentSessions: prioritizePinnedRecentSessions,
            prioritizePinnedRunningSessions: prioritizePinnedRunningSessions,
            filters: filters,
            supportsAdvancedFilters: supportsAdvancedFilters,
            exhaustedProjectPaths: exhaustedProjectPaths,
            projectSessionDisplayLimits: projectSessionDisplayLimits,
            searchQuery: searchQuery,
            isLoadingMore: false,
            isInitialLoading: isInitialLoading,
            hasMoreSessions: hasMoreSessions,
            currentProjectFilter: currentProjectFilter,
            onNewSession: () {},
            onTapRunning: (
              id, {
              projectPath,
              workspace,
              gitBranch,
              worktreePath,
              provider,
              permissionMode,
              sandboxMode,
              approvalPolicy,
              approvalsReviewer,
            }) => onTapRunning?.call(id),
            onApprovePermission: onApprove,
            onStopSession: (_) {},
            onResumeSession: (_) {},
            onLongPressRecentSession: (_, _) {},
            onArchiveSession: (_) {},
            onLongPressRunningSession: (_, _) {},
            onSelectProject: onSelectProject ?? (_) {},
            onLoadMore: () {},
            onLoadMoreProject: onLoadMoreProject ?? (_) {},
            providerFilter: ProviderFilter.all,
            namedOnly: false,
            onToggleProvider: () {},
            onToggleNamed: () {},
            showMacOSNativeAppBanner: showMacOSNativeAppBanner,
            usageOverride: usageOverride,
            onOpenUsageSettings: onOpenUsageSettings,
            onDismissMacOSNativeAppBanner: onDismissMacOSNativeAppBanner,
          ),
        ),
      ),
    ),
  );
}

Future<void> _useGroupedLayout() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool('session_list_group_recent_sessions', true);
}

void main() {
  late _MockBridgeService mockBridge;
  late SessionListCubit cubit;
  late DraftService draftService;
  late RevenueCatService revenueCatService;
  late SupportBannerService supportBannerService;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    draftService = DraftService(prefs);
    revenueCatService = RevenueCatService(
      publicApiKey: '',
      platform: TargetPlatform.macOS,
    );
    supportBannerService = SupportBannerService(
      prefs: prefs,
      reviewService: InAppReviewService(
        prefs: prefs,
        appVersionLoader: () async => '1.0.0',
      ),
    );
    mockBridge = _MockBridgeService();
    cubit = SessionListCubit(bridge: mockBridge);
  });

  tearDown(() async {
    cubit.close();
    mockBridge.dispose();
    await revenueCatService.dispose();
  });

  testWidgets('changes the Running filter in agent settings', (tester) async {
    final settings = SettingsCubit(await SharedPreferences.getInstance());
    addTearDown(settings.close);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: settings),
          BlocProvider.value(value: cubit),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('ja'),
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SingleChildScrollView(
              child: AgentsSettingsSection(
                state: settings.state,
                visibility: const SettingsVisibility(hasBridgeUrl: true),
              ),
            ),
          ),
        ),
      ),
    );
    final toggle = find.byKey(const ValueKey('hide_running_workers_toggle'));
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(cubit.state.runningManualOnly, isTrue);
    expect(cubit.state.recentOrigin, RecentOrigin.manual);
  });

  testWidgets('history shortcut scrolls past a long Running list', (
    tester,
  ) async {
    await tester.pumpWidget(
      _buildHomeContent(
        sessions: List.generate(30, (i) => _runningSession(id: 'live-$i')),
        recentSessions: [_session(id: 'older')],
        cubit: cubit,
        draftService: draftService,
        revenueCatService: revenueCatService,
        supportBannerService: supportBannerService,
      ),
    );
    await tester.pumpAndSettle();
    final history = find.byKey(const ValueKey('search_button')).hitTestable();
    expect(history, findsNothing);
    tester.state<HomeContentState>(find.byType(HomeContent)).revealHistory();
    await tester.pumpAndSettle();
    expect(history, findsOneWidget);
  });

  testWidgets(
    'hides even pinned workers, keeps approvals actionable, dedupes history and has no inline filter',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(500, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SessionInfo worker(String id, {bool approve = false, String? issue}) =>
          SessionInfo.fromJson({
            'id': id,
            'provider': 'codex',
            'claudeSessionId': 'thread-$id',
            'projectPath': '/tmp/test',
            'status': approve ? 'waiting_approval' : 'idle',
            'botOrigin': {
              'botId': 'bot',
              'operationId': 'start-$id',
              'issue': ?issue,
            },
            if (approve)
              'pendingPermission': {
                'toolName': 'Bash',
                'toolUseId': 'req',
                'input': {'command': 'test'},
              },
          });
      String? approved;
      final hidden = worker('hidden');
      await tester.pumpWidget(
        _buildHomeContent(
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
          sessions: [
            _runningSession(id: 'manual'),
            hidden,
            worker('review', approve: true),
            worker('interrupted', issue: 'unknown'),
            worker('failed', issue: 'failure'),
          ],
          pinnedSessionKeys: {runningSessionPinKey(hidden)!},
          prioritizePinnedRunningSessions: true,
          recentSessions: [
            _session(id: 'thread-hidden'),
            _session(id: 'older'),
          ],
          onApprove: (id, tool, {bool clearContext = false}) =>
              approved = '$id/$tool',
        ),
      );
      await tester.pump();
      Finder key(String id) => find.byKey(ValueKey(id));
      // Collapsed: a pill for each worker, cards for those that need the user.
      expect(key('worker_group_bot:bot'), findsOneWidget);
      expect(key('worker_pill_hidden'), findsOneWidget);
      expect(key('running_session_hidden'), findsNothing);
      expect(key('running_session_review'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: key('worker_group_toggle_bot:bot'),
          matching: find.byIcon(Icons.chevron_right),
        ),
      );
      await tester.pump();
      expect(key('running_session_hidden'), findsOneWidget);
      expect(key('running_origin_filter'), findsNothing);
      expect(key('running_workers_toggle'), findsNothing);
      cubit.setRunningManualOnly(true);
      await tester.pumpAndSettle();
      expect(key('running_session_hidden'), findsNothing);
      expect(key('worker_pill_review'), findsNothing);
      expect(find.text('test prompt for thread-hidden'), findsNothing);
      expect(find.text('test prompt for older'), findsOneWidget);
      for (final id in ['review', 'interrupted', 'failed', 'manual']) {
        expect(key('running_session_$id'), findsOneWidget);
      }
      await tester.tap(key('approve_button'));
      await tester.pump();
      expect(approved, 'review/req');
      cubit.setRunningManualOnly(false);
      await tester.pump();
      expect(key('running_session_hidden'), findsOneWidget);
    },
  );

  testWidgets('keeps the workers of a session below its card', (tester) async {
    await tester.binding.setSurfaceSize(const Size(500, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SessionInfo worker(String id, String parent, {bool live = false}) =>
        SessionInfo.fromJson({
          'id': id,
          'provider': 'antigravity',
          'name': 'Name $id',
          'claudeSessionId': 'thread-$id',
          'projectPath': '/tmp/test',
          'status': 'running',
          'workerOrigin': {
            'kind': 'session',
            'provider': 'claude',
            'conversationId': parent,
            'name': 'Parent $parent',
            if (live) 'sessionId': 'live',
          },
        });
    final opened = <String>[];
    Future<void> show(List<SessionInfo> sessions) async {
      await tester.pumpWidget(
        _buildHomeContent(
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
          sessions: sessions,
          onTapRunning: opened.add,
        ),
      );
      await tester.pump();
    }

    Finder key(String id) => find.byKey(ValueKey(id));
    final parent = _runningSession(id: 'live', claudeSessionId: 'p1');
    await show([
      worker('w1', 'p1', live: true),
      _runningSession(id: 'manual'),
      parent,
      worker('w2', 'p1', live: true),
      worker('w3', 'p2'),
    ]);
    final group = key('worker_group_session:claude:p1');
    for (final id in [
      'running_session_live',
      'worker_pill_w1',
      'worker_pill_w2',
    ]) {
      expect(find.descendant(of: group, matching: key(id)), findsOneWidget);
    }
    // The summary bar counts the workers with an icon and a number.
    Finder inBar(String key, Finder matching) => find.descendant(
      of: find.byKey(ValueKey('worker_group_toggle_$key')),
      matching: matching,
    );
    final workersIcon = find.byWidgetPredicate(
      (w) => w is BotIcon && w.glyph == BotGlyph.workers,
    );
    expect(inBar('session:claude:p1', workersIcon), findsOneWidget);
    expect(inBar('session:claude:p1', find.text('2')), findsOneWidget);
    expect(find.bySemanticsLabel('2 workers'), findsOneWidget);
    // The parent has ended: a header stands in for its card.
    expect(find.text('Parent p2'), findsOneWidget);
    expect(find.text(' (ended)'), findsOneWidget);
    expect(inBar('session:claude:p2', find.text('1')), findsOneWidget);
    expect(find.bySemanticsLabel('1 worker'), findsOneWidget);
    expect(find.textContaining('worker'), findsNothing);
    // The group stays where the parent was.
    expect(
      tester.getTopLeft(key('running_session_manual')).dy,
      lessThan(tester.getTopLeft(group).dy),
    );

    // A pill opens its worker and leaves the group collapsed.
    await tester.tap(key('worker_pill_w1'));
    await tester.pump();
    expect(opened, ['w1']);
    expect(key('running_session_w1'), findsNothing);

    // The empty part of the bar and the chevron expand it.
    await tester.tap(
      find.descendant(of: group, matching: find.byIcon(Icons.chevron_right)),
    );
    await tester.pump();
    expect(key('running_session_w1'), findsOneWidget);
    expect(key('running_session_w2'), findsOneWidget);
    expect(key('running_session_w3'), findsNothing);

    // It stays expanded when the parent ends.
    await show([worker('w1', 'p1')]);
    expect(find.text('Parent p1'), findsOneWidget);
    expect(find.text(' (ended)'), findsOneWidget);
    expect(key('running_session_w1'), findsOneWidget);

    cubit.setRunningManualOnly(true);
    await tester.pump();
    await show([parent, worker('w1', 'p1', live: true), worker('w3', 'p2')]);
    expect(key('running_session_live'), findsOneWidget);
    expect(find.textContaining('(ended)'), findsNothing);
    expect(find.textContaining('worker'), findsNothing);
    expect(workersIcon, findsNothing);
  });

  group('worker group', () {
    SessionInfo worker(
      String id, {
      String status = 'idle',
      bool background = false,
      String? parent,
    }) => SessionInfo.fromJson({
      'id': id,
      'provider': 'codex',
      'name': 'Name $id',
      'projectPath': '/tmp/test',
      'status': status,
      'waitingForBackground': background,
      if (parent == null)
        'botOrigin': {'botId': 'bot', 'operationId': 'start-$id'}
      else
        'workerOrigin': {
          'kind': 'session',
          'provider': 'claude',
          'conversationId': parent,
          'sessionId': 'live',
          'name': 'Parent',
        },
    });
    Finder key(String id) => find.byKey(ValueKey(id));

    Future<void> show(
      WidgetTester tester,
      List<SessionInfo> sessions, {
      Set<String> unseen = const {},
      BotCubit? botCubit,
    }) async {
      await tester.binding.setSurfaceSize(const Size(900, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _buildHomeContent(
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
          sessions: sessions,
          unseenSessionIds: unseen,
          botCubit: botCubit,
        ),
      );
      await tester.pump();
    }

    testWidgets('a bot header shows only the avatar, name and chat icon', (
      tester,
    ) async {
      final bots = _FakeBotCubit(
        BotState(
          display: BotDisplay.tabs,
          supported: true,
          loaded: true,
          bots: [
            BotProfile({
              'id': 'bot',
              'name': 'Release helper',
              'version': 1,
              'provider': 'codex',
            }),
          ],
        ),
      );
      addTearDown(bots.close);
      await show(tester, [worker('w1')], botCubit: bots);

      final header = key('worker_group_header');
      Finder inHeader(Finder matching) =>
          find.descendant(of: header, matching: matching);
      final texts = tester.widgetList<Text>(inHeader(find.byType(Text)));
      expect(texts.map((t) => t.data), ['Release helper']);
      expect(
        texts.single.style!.color,
        AppTheme.darkTheme.colorScheme.onSurface,
      );
      expect(
        inHeader(find.byIcon(Icons.chat_bubble_outline_rounded)),
        findsOneWidget,
      );
      expect(inHeader(find.byIcon(Icons.chevron_right)), findsNothing);
    });

    testWidgets(
      'worker pills show background work separately from the main turn',
      (tester) async {
        await show(tester, [
          worker('idle'),
          worker('tasks').copyWith(backgroundTaskCount: 2),
          worker('agents')
              .copyWith(backgroundTaskCount: 1, backgroundAgentCount: 1),
          worker('both')
              .copyWith(backgroundTaskCount: 3, backgroundAgentCount: 1),
        ]);
        final colors = AppTheme.darkTheme.extension<AppColors>()!;
        Finder icon(String id, IconData data) => find.descendant(
          of: key('worker_pill_background_$id'),
          matching: find.byIcon(data),
        );
        const hub = Icons.hub_outlined;
        const layers = Icons.layers_outlined;
        expect(key('worker_pill_background_idle'), findsNothing);
        expect(icon('tasks', hub), findsNothing);
        expect(icon('agents', layers), findsNothing);
        for (final finder in [
          icon('tasks', layers),
          icon('agents', hub),
          icon('both', hub),
          icon('both', layers),
        ]) {
          expect(tester.widget<Icon>(finder).color, colors.statusRunning);
        }
        final offset =
            tester.getCenter(icon('both', layers)) -
            tester.getCenter(icon('both', hub));
        expect(offset.dx, greaterThan(0));
        expect(offset.dy, greaterThan(0));
        final pill = key('worker_pill_both');
        expect(
          tester
              .widget<SessionStatusDot>(
                find.descendant(
                  of: pill,
                  matching: find.byType(SessionStatusDot),
                ),
              )
              .color,
          colors.statusIdle,
        );
        final l = AppLocalizations.of(tester.element(pill));
        final tooltip = tester.widget<Tooltip>(
          find.ancestor(of: pill, matching: find.byType(Tooltip)).first,
        );
        expect(tooltip.message, contains(l.sessionCardBackgroundAgents(1)));
        expect(tooltip.message, contains(l.sessionCardBackgroundTasks(2)));
      },
    );

    testWidgets('pills put attention, working and unseen workers first', (
      tester,
    ) async {
      final workers = [
        worker('ready1'),
        worker('tasks').copyWith(backgroundTaskCount: 1),
        worker('background', status: 'running', background: true),
        worker('unseen'),
        worker('working1', status: 'running'),
        worker('ready2'),
        worker('failed', status: 'error'),
        worker('working2', status: 'running'),
        worker('approval', status: 'waiting_approval'),
      ];
      await show(tester, workers, unseen: {'unseen'});

      List<String> ordered(String prefix, double Function(Offset) axis) {
        double at(SessionInfo w) =>
            axis(tester.getTopLeft(key('$prefix${w.id}')));
        return ([
          ...workers,
        ]..sort((a, b) => at(a).compareTo(at(b)))).map((w) => w.id).toList();
      }

      expect(ordered('worker_pill_', (o) => o.dx), [
        'failed',
        'approval',
        'working1',
        'working2',
        'tasks',
        'unseen',
        'ready1',
        'background',
        'ready2',
      ]);

      // The cards keep the order of the list, whatever the workers do.
      cubit.toggleWorkerGroup('bot:bot');
      await tester.pump();
      await tester.pump();
      expect(
        ordered('running_session_', (o) => o.dy),
        workers.map((w) => w.id),
      );
    });

    testWidgets('bot and session groups share one frame and line up', (
      tester,
    ) async {
      await show(tester, [
        _runningSession(id: 'live', claudeSessionId: 'p1'),
        worker('w1', parent: 'p1'),
        _runningSession(id: 'manual'),
        worker('w2'),
      ]);
      cubit.toggleWorkerGroup('session:claude:p1');
      cubit.toggleWorkerGroup('bot:bot');
      await tester.pump();
      await tester.pump();

      (double, double) sides(Finder finder) {
        final rect = tester.getRect(finder);
        return (rect.left, rect.right);
      }

      Finder frame(String group) => find.descendant(
        of: key('worker_group_$group'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              switch (w.decoration) {
                BoxDecoration(:final color, border: _?) =>
                  color == AppTheme.darkTheme.colorScheme.surfaceContainerLow,
                _ => false,
              },
        ),
      );
      Finder surface(String id) =>
          find.descendant(of: key(id), matching: find.byType(Card));
      const session = 'session:claude:p1';
      const bot = 'bot:bot';

      // Both frames are as wide as a session on its own.
      final single = sides(surface('running_session_manual'));
      expect(sides(frame(session)), single);
      expect(sides(frame(bot)), single);

      // The parent fills the top of the frame and has no outline of its own.
      final parent = tester.getRect(surface('running_session_live'));
      final outer = tester.getRect(frame(session));
      expect(parent.topLeft, outer.topLeft);
      expect(parent.right, outer.right);
      final card = tester.widget<Card>(surface('running_session_live'));
      expect(card.margin, EdgeInsets.zero);
      expect((card.shape! as RoundedRectangleBorder).side, BorderSide.none);
      // Nothing separates it from the workers, not even a change of color.
      expect(card.color, Colors.transparent);
      expect(
        find.descendant(
          of: key('running_session_live'),
          matching: find.byType(Divider),
        ),
        findsNothing,
      );

      // The workers look the same below a bot and below a session.
      Finder icon(String group) => find.descendant(
        of: key('worker_group_toggle_$group'),
        matching: find.byType(BotIcon),
      );
      expect(
        sides(key('worker_group_toggle_$session')),
        sides(key('worker_group_toggle_$bot')),
      );
      expect(sides(icon(session)), sides(icon(bot)));
      final worker1 = sides(surface('running_session_w1'));
      expect(worker1, sides(surface('running_session_w2')));
      expect(worker1, (single.$1 + 4, single.$2 - 4));
    });

    testWidgets(
      'summary bar colors workers icon and count by highest-priority worker status',
      (tester) async {
        final theme = AppTheme.darkTheme;
        final appColors = theme.extension<AppColors>()!;

        Future<void> expectSummaryColor({
          required List<SessionInfo> sessions,
          Set<String> unseen = const {},
          required Color expectedColor,
        }) async {
          await show(tester, sessions, unseen: unseen);
          final bar = key('worker_group_toggle_bot:bot');
          final botIcon = tester.widget<BotIcon>(
            find.descendant(
              of: bar,
              matching: find.byWidgetPredicate(
                (w) => w is BotIcon && w.glyph == BotGlyph.workers,
              ),
            ),
          );
          final countText = tester.widget<Text>(
            find.descendant(of: bar, matching: find.text('${sessions.length}')),
          );
          final chevron = tester.widget<Icon>(
            find.descendant(
              of: bar,
              matching: find.byIcon(Icons.chevron_right),
            ),
          );
          expect(botIcon.color, expectedColor);
          expect(countText.style?.color, expectedColor);
          expect(chevron.color, appColors.subtleText);
        }

        // Needs attention (error) wins over working, unseen, and idle.
        await expectSummaryColor(
          sessions: [
            worker('idle'),
            worker('unseen'),
            worker('running', status: 'running'),
            worker('failed', status: 'error'),
          ],
          unseen: const {'unseen'},
          expectedColor: appColors.statusApproval,
        );

        // Needs attention (waiting_approval) wins over working.
        await expectSummaryColor(
          sessions: [
            worker('running', status: 'running'),
            worker('approval', status: 'waiting_approval'),
          ],
          expectedColor: appColors.statusApproval,
        );

        // Working wins over unseen and idle.
        await expectSummaryColor(
          sessions: [
            worker('idle'),
            worker('unseen'),
            worker('running', status: 'running'),
          ],
          unseen: const {'unseen'},
          expectedColor: appColors.statusRunning,
        );

        await expectSummaryColor(
          sessions: [
            worker('idle'),
            worker('unseen'),
            worker('tasks').copyWith(backgroundTaskCount: 1),
          ],
          unseen: const {'unseen'},
          expectedColor: appColors.statusRunning,
        );

        // Unseen ready wins over read idle and waiting.
        await expectSummaryColor(
          sessions: [
            worker('idle'),
            worker('waiting', status: 'running', background: true),
            worker('unseen'),
          ],
          unseen: const {'unseen'},
          expectedColor: theme.colorScheme.onSurface,
        );

        // Idle / waiting falls back to statusIdle.
        await expectSummaryColor(
          sessions: [
            worker('idle'),
            worker('waiting', status: 'running', background: true),
          ],
          expectedColor: appColors.statusIdle,
        );
      },
    );

    testWidgets(
      'pills use status-colored borders instead of provider borders while preserving provider icon color',
      (tester) async {
        SessionInfo providerWorker(
          String id, {
          required String provider,
          String status = 'idle',
          bool background = false,
        }) => SessionInfo.fromJson({
          'id': id,
          'provider': provider,
          'name': 'Name $id',
          'projectPath': '/tmp/test',
          'status': status,
          'waitingForBackground': background,
          'botOrigin': {'botId': 'bot', 'operationId': 'start-$id'},
        });

        final workers = [
          providerWorker('err', provider: 'codex', status: 'error'),
          providerWorker('run', provider: 'claude', status: 'running'),
          providerWorker('unseen', provider: 'antigravity', status: 'idle'),
          providerWorker('idle', provider: 'codex', status: 'idle'),
        ];
        final group = runningGroups(
          workers,
          hideWorkers: false,
          prioritizePins: false,
          pinnedSessionKeys: const {},
          pinnedProjectPaths: const {},
        ).single;

        for (final theme in [AppTheme.darkTheme, AppTheme.lightTheme]) {
          final isDark = theme.brightness == Brightness.dark;
          final appColors = theme.extension<AppColors>()!;
          final expectedStatusColors = {
            'err': appColors.statusApproval,
            'run': appColors.statusRunning,
            'unseen': theme.colorScheme.onSurface,
            'idle': appColors.statusIdle,
          };
          final expectedProviders = {
            'err': Provider.codex,
            'run': Provider.claude,
            'unseen': Provider.antigravity,
            'idle': Provider.codex,
          };

          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              theme: theme,
              themeAnimationDuration: Duration.zero,
              home: Scaffold(
                body: WorkerGroupCard(
                  group: group,
                  expanded: false,
                  showSummary: true,
                  unseenSessionIds: const {'unseen'},
                  selectedSessionId: 'run',
                  onToggle: () {},
                  onOpenWorker: (_) {},
                  cardBuilder: (_, {bool isGroupParent = false}) =>
                      const SizedBox.shrink(),
                ),
              ),
            ),
          );
          await tester.pump();

          for (final id in expectedStatusColors.keys) {
            final pillFinder = key('worker_pill_$id');
            final statusColor = expectedStatusColors[id]!;
            final providerStyle = providerStyleOf(
              theme.colorScheme,
              expectedProviders[id]!,
            );
            final material = tester.widget<Material>(
              find
                  .ancestor(
                    of: pillFinder,
                    matching: find.byWidgetPredicate(
                      (w) => w is Material && w.shape is StadiumBorder,
                    ),
                  )
                  .first,
            );
            final side = (material.shape! as StadiumBorder).side;
            if (id == 'run') {
              expect(side.color, statusColor);
              expect(side.width, 1.6);
            } else {
              expect(
                side.color,
                statusColor.withValues(alpha: isDark ? 0.42 : 0.32),
              );
              expect(side.width, 1);
              expect(side.color, isNot(providerStyle.border));
            }

            final dot = tester.widget<SessionStatusDot>(
              find.descendant(
                of: pillFinder,
                matching: find.byType(SessionStatusDot),
              ),
            );
            expect(dot.color, statusColor);

            final icon = tester.widget<ProviderIcon>(
              find.descendant(
                of: pillFinder,
                matching: find.byType(ProviderIcon),
              ),
            );
            expect(icon.color, providerStyle.foreground);
          }
        }
      },
    );
  });

  group('HomeContent skeleton', () {
    testWidgets('lists a workspace Project with no loaded recent session', (
      tester,
    ) async {
      String? selectedProject;
      await tester.pumpWidget(
        _buildHomeContent(
          workspaceProjects: const [
            WorkspaceProject(
              id: 'mobile-api',
              name: 'Mobile + API',
              rootPaths: ['/workspace/mobile', '/workspace/api'],
              createdAt: '2026-09-01T00:00:00Z',
              updatedAt: '2026-09-01T00:00:00Z',
            ),
          ],
          onSelectProject: (project) => selectedProject = project,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Mobile + API'), findsOneWidget);

      await tester.tap(find.text('Mobile + API'));
      await tester.pumpAndSettle();
      expect(selectedProject, 'project:mobile-api');
    });

    testWidgets('lists both a workspace Project and its primary folder', (
      tester,
    ) async {
      String? selectedProject;
      final assignedSession = RecentSession(
        sessionId: 'assigned-session',
        firstPrompt: 'assigned prompt',
        created: '2025-01-01T00:00:00Z',
        modified: '2025-01-01T00:00:00Z',
        gitBranch: 'main',
        projectPath: '/workspace/.worktrees/feature',
        isSidechain: false,
        workspace: const SessionWorkspaceInfo(
          kind: 'project',
          projectId: 'flutter-apps',
          projectName: 'Flutter apps',
          rootPaths: ['/workspace/flutter-primary', '/workspace/flutter-ui'],
        ),
      );
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [assignedSession],
          accumulatedProjectPaths: const {'/workspace/.worktrees/feature'},
          workspaceProjects: const [
            WorkspaceProject(
              id: 'flutter-apps',
              name: 'Flutter apps',
              rootPaths: [
                '/workspace/flutter-primary',
                '/workspace/flutter-ui',
              ],
              createdAt: '2026-09-01T00:00:00Z',
              updatedAt: '2026-09-01T00:00:00Z',
            ),
          ],
          onSelectProject: (project) => selectedProject = project,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Flutter apps'), findsWidgets);
      expect(find.text('flutter-primary'), findsOneWidget);
      expect(find.text('feature'), findsNothing);
      expect(
        tester.getTopLeft(find.text('Flutter apps').first).dy,
        lessThan(tester.getTopLeft(find.text('flutter-primary')).dy),
      );

      await tester.tap(
        find.byKey(const ValueKey('project_option_/workspace/flutter-primary')),
      );
      await tester.pumpAndSettle();
      expect(selectedProject, '/workspace/flutter-primary');

      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('project_option_project:flutter-apps')),
      );
      await tester.pumpAndSettle();
      expect(selectedProject, 'project:flutter-apps');
    });

    testWidgets(
      'keeps a folder filter when assigned and unassigned sessions share it',
      (tester) async {
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: [
              _session(
                id: 'removed-project-session',
                projectPath: '/workspace/shared',
                workspace: const SessionWorkspaceInfo(
                  kind: 'project',
                  projectId: 'removed-project',
                  projectName: 'Removed Project',
                  rootPaths: ['/workspace/shared'],
                ),
              ),
              _session(
                id: 'ordinary-session',
                projectPath: '/workspace/shared',
              ),
            ],
            accumulatedProjectPaths: const {'/workspace/shared'},
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
        await tester.pumpAndSettle();
        expect(find.text('Removed Project'), findsWidgets);
        expect(
          find.byKey(const ValueKey('project_option_/workspace/shared')),
          findsOneWidget,
        );
      },
    );

    for (final prioritize in [false, true]) {
      testWidgets('pending cards follow running cards within launch order '
          '(pin priority $prioritize)', (tester) async {
        await tester.binding.setSurfaceSize(const Size(800, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        OfflinePendingAction pending(
          String id, {
          String? projectId,
          bool queued = false,
        }) => OfflinePendingAction(
          id: id,
          kind: queued
              ? OfflinePendingActionKind.start
              : OfflinePendingActionKind.resume,
          state: queued
              ? OfflinePendingActionState.queuedForReconnect
              : OfflinePendingActionState.processing,
          sessionId: queued ? null : id,
          projectPath: '/work/$id',
          projectId: projectId,
          provider: 'claude',
          createdAt: DateTime.utc(2026),
        );
        await tester.pumpWidget(
          _buildHomeContent(
            sessions: [
              _runningSession(id: 'other'),
              _runningSession(
                id: 'project',
                projectId: 'fav',
                projectName: 'Favorite',
              ),
              _runningSession(id: 'pinned', claudeSessionId: 'active'),
            ],
            offlinePendingActions: [
              pending('plain'),
              pending('restore'),
              pending('queued', projectId: 'fav', queued: true),
              pending('path'),
            ],
            pinnedProjectPaths: const {'project:fav', '/work/path'},
            pinnedSessionKeys: {
              for (final id in ['active', 'restore'])
                sessionPinKey(
                  provider: 'claude',
                  projectPath: '/work/$id',
                  sessionId: id,
                ),
            },
            prioritizePinnedRunningSessions: prioritize,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.byType(OfflinePendingSessionCard), findsNWidgets(4));
        final order = prioritize
            ? [
                'running_session_pinned',
                'pending_session_restore',
                'running_session_project',
                'pending_session_queued',
                'pending_session_path',
                'running_session_other',
                'pending_session_plain',
              ]
            : [
                'running_session_other',
                'running_session_project',
                'running_session_pinned',
                'pending_session_plain',
                'pending_session_restore',
                'pending_session_queued',
                'pending_session_path',
              ];
        var previous = double.negativeInfinity;
        for (final key in order) {
          final top = tester.getTopLeft(find.byKey(ValueKey(key))).dy;
          expect(top, greaterThan(previous), reason: key);
          previous = top;
        }
      });
    }

    testWidgets('keeps running sessions in the given order unless pinned '
        'priority is on', (tester) async {
      Widget build({required bool prioritize}) => _buildHomeContent(
        sessions: [
          _runningSession(
            id: 'other',
            projectPath: '/workspace/other',
            projectId: 'other',
            projectName: 'Other Project',
          ),
          _runningSession(
            id: 'pinned-project',
            projectPath: '/workspace/pinned',
            projectId: 'pinned',
            projectName: 'Pinned Project',
          ),
          _runningSession(
            id: 'pinned-session',
            projectPath: '/workspace/third',
            projectId: 'third',
            projectName: 'Third Project',
            claudeSessionId: 'provider-session',
          ),
        ],
        pinnedProjectPaths: const {'project:pinned'},
        pinnedSessionKeys: {
          sessionPinKey(
            provider: null,
            projectPath: '/workspace/third',
            sessionId: 'provider-session',
          ),
        },
        prioritizePinnedRunningSessions: prioritize,
        cubit: cubit,
        draftService: draftService,
        revenueCatService: revenueCatService,
        supportBannerService: supportBannerService,
      );
      double top(String id) =>
          tester.getTopLeft(find.byKey(ValueKey('running_session_$id'))).dy;

      await tester.pumpWidget(build(prioritize: false));
      await tester.pump(const Duration(milliseconds: 100));
      expect(top('other'), lessThan(top('pinned-project')));
      expect(top('pinned-project'), lessThan(top('pinned-session')));

      await tester.pumpWidget(build(prioritize: true));
      await tester.pump(const Duration(milliseconds: 100));
      expect(top('pinned-session'), lessThan(top('pinned-project')));
      expect(top('pinned-project'), lessThan(top('other')));
    });

    testWidgets('prioritizes a pinned workspace Project in running sessions '
        'and the project filter', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          sessions: [
            _runningSession(
              id: 'other',
              projectPath: '/workspace/other',
              projectId: 'other',
              projectName: 'Other Project',
            ),
            _runningSession(
              id: 'pinned',
              projectPath: '/workspace/pinned',
              projectId: 'pinned',
              projectName: 'Pinned Project',
            ),
          ],
          workspaceProjects: const [
            WorkspaceProject(
              id: 'other',
              name: 'Other Project',
              rootPaths: ['/workspace/other'],
              createdAt: '2026-09-01T00:00:00Z',
              updatedAt: '2026-09-01T00:00:00Z',
            ),
            WorkspaceProject(
              id: 'pinned',
              name: 'Pinned Project',
              rootPaths: ['/workspace/pinned'],
              createdAt: '2026-09-01T00:00:00Z',
              updatedAt: '2026-09-01T00:00:00Z',
            ),
          ],
          pinnedProjectPaths: const {'project:pinned'},
          prioritizePinnedRunningSessions: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester
            .getTopLeft(find.byKey(const ValueKey('running_session_pinned')))
            .dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const ValueKey('running_session_other')))
              .dy,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.getTopLeft(find.text('Pinned Project').last).dy,
        lessThan(tester.getTopLeft(find.text('Other Project').last).dy),
      );
    });

    testWidgets('shows SessionListSkeleton when isInitialLoading is true and '
        'no sessions exist', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: const [],
            isInitialLoading: true,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump();

        expect(find.byType(SessionListSkeleton), findsOneWidget);
        expect(find.text('Recent Sessions'), findsOneWidget);
        expect(find.text('No active sessions'), findsOneWidget);
        expect(find.text('Loading sessions...'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('session_list_loading_status')),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('Loading sessions...'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp('Implement the new feature')),
          findsNothing,
        );
      } finally {
        semantics.dispose();
      }
    });

    testWidgets('shows empty state when isInitialLoading is false and '
        'no sessions exist', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: const [],
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // Skeletonizer should NOT be present
      expect(find.byType(SessionListSkeleton), findsNothing);
      // Empty state should show the "New Session" button
      expect(find.text('New Session'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('No active sessions'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('running_sessions_empty_message')),
        findsOneWidget,
      );
    });

    testWidgets('records the header width for the usage settings preview', (
      tester,
    ) async {
      // A narrow sidebar: the preview must shrink the way this pane does.
      tester.view.physicalSize = const Size(260, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      RunningSessionsHeader.lastListWidth = null;

      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          usageOverride: const [
            UsageInfo(
              provider: 'codex',
              sevenDay: UsageWindow(utilization: 14, resetsAt: ''),
            ),
          ],
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // 260 minus the 12px list padding on each side.
      expect(RunningSessionsHeader.lastListWidth, 236);
    });

    testWidgets('keeps Codex usage visible when no session is active', (
      tester,
    ) async {
      var tapCount = 0;
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          usageOverride: const [
            UsageInfo(
              provider: 'codex',
              sevenDay: UsageWindow(utilization: 14, resetsAt: ''),
            ),
          ],
          onOpenUsageSettings: () => tapCount++,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(find.text('Running'), findsOneWidget);
      expect(find.text('No active sessions'), findsOneWidget);
      expect(find.text('Remaining'), findsNothing);
      expect(
        find.byKey(const ValueKey('usage_summary_icon_codex')),
        findsOneWidget,
      );
      expect(find.text('1w 86%', findRichText: true), findsOneWidget);
      expect(
        tester
            .getRect(find.byKey(const ValueKey('usage_summary_button')))
            .height,
        44,
      );

      await tester.tap(find.byKey(const ValueKey('usage_summary_button')));
      expect(tapCount, 1);
    });

    testWidgets('shows Claude and Codex usage on a narrow scaled screen', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          usageOverride: const [
            UsageInfo(
              provider: 'codex',
              sevenDay: UsageWindow(utilization: 47, resetsAt: ''),
            ),
            UsageInfo(
              provider: 'claude',
              fiveHour: UsageWindow(utilization: 20, resetsAt: ''),
              sevenDay: UsageWindow(utilization: 60, resetsAt: ''),
            ),
          ],
          onOpenUsageSettings: () {},
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('Remaining'), findsNothing);
      expect(
        find.byKey(const ValueKey('usage_summary_icon_claude')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('usage_summary_icon_codex')),
        findsOneWidget,
      );
      final button = tester.getRect(
        find.byKey(const ValueKey('usage_summary_button')),
      );
      expect(button.height, 44);
      final summary = tester.getRect(
        find.byKey(const ValueKey('usage_summary')),
      );
      expect(summary.right, lessThanOrEqualTo(button.right + 0.1));
      expect(summary.bottom, lessThanOrEqualTo(button.bottom + 0.1));
    });

    testWidgets('keeps the 44px usage target with an active session', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          sessions: [_runningSession(id: 'r1')],
          recentSessions: [_session(id: 's1')],
          usageOverride: const [
            UsageInfo(
              provider: 'codex',
              sevenDay: UsageWindow(utilization: 14, resetsAt: ''),
            ),
          ],
          onOpenUsageSettings: () {},
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(
        tester
            .getRect(find.byKey(const ValueKey('usage_summary_button')))
            .height,
        44,
      );
      final icon = tester.widget<Icon>(
        find.byKey(const ValueKey('running_sessions_header_icon')),
      );
      expect(icon.icon, Icons.play_arrow_rounded);
      expect(icon.shadows, isNull);
      expect(
        find.ancestor(
          of: find.byKey(const ValueKey('running_sessions_header_icon')),
          matching: find.byType(RepaintBoundary),
        ),
        findsAtLeastNWidgets(1),
      );
      final header = tester.widget<RunningSessionsHeader>(
        find.byType(RunningSessionsHeader),
      );
      expect(header.animate, isTrue);

      final labelCenterY = tester
          .getCenter(
            find.byKey(const ValueKey('running_sessions_header_label')),
          )
          .dy;
      final usageCenterY = tester
          .getCenter(find.byKey(const ValueKey('usage_summary')))
          .dy;
      expect((labelCenterY - usageCenterY).abs(), lessThanOrEqualTo(1.5));
    });

    testWidgets(
      'does not animate RunningSessionsHeader when running sessions are idle/ready',
      (tester) async {
        await tester.pumpWidget(
          _buildHomeContent(
            sessions: [_runningSession(id: 'idle-1', status: 'idle')],
            recentSessions: [_session(id: 's1')],
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        // If no continuous ticker is running, pumpAndSettle completes cleanly.
        await tester.pumpAndSettle();

        final header = tester.widget<RunningSessionsHeader>(
          find.byType(RunningSessionsHeader),
        );
        expect(header.animate, isFalse);
      },
    );

    testWidgets('shows real session cards (not skeleton) when sessions exist '
        'and isInitialLoading is false', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [
            _session(id: 's1'),
            _session(id: 's2'),
          ],
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // No skeleton
      expect(find.byType(SessionListSkeleton), findsNothing);
      // Real session cards should be visible
      expect(find.text('test prompt for s1'), findsOneWidget);
      expect(find.text('test prompt for s2'), findsOneWidget);
    });

    testWidgets('hides a project after its recent sessions are exhausted', (
      tester,
    ) async {
      await _useGroupedLayout();
      const emptyProject = '/home/user/empty-project';
      const activeProject = '/home/user/active-project';
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1', projectPath: activeProject)],
          accumulatedProjectPaths: const {emptyProject, activeProject},
          exhaustedProjectPaths: const {emptyProject, activeProject},
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('project_header_$emptyProject')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('project_header_$activeProject')),
        findsOneWidget,
      );
    });

    testWidgets('hides an unloaded project until it has a session', (
      tester,
    ) async {
      const unloadedProject = '/home/user/unloaded-project';
      await tester.pumpWidget(
        _buildHomeContent(
          accumulatedProjectPaths: const {unloadedProject},
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('project_header_$unloadedProject')),
        findsNothing,
      );
    });

    testWidgets(
      'keeps global pagination when empty project headers are hidden',
      (tester) async {
        const unloadedProject = '/home/user/unloaded-project';
        await tester.pumpWidget(
          _buildHomeContent(
            accumulatedProjectPaths: const {unloadedProject},
            hasMoreSessions: true,
            isInitialLoading: false,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('project_header_$unloadedProject')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('load_more_button')), findsOneWidget);
      },
    );

    testWidgets('shows only five sessions per project by default', (
      tester,
    ) async {
      await _useGroupedLayout();
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [for (var i = 1; i <= 6; i++) _session(id: 's$i')],
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(find.text('test prompt for s1'), findsOneWidget);
      expect(find.text('test prompt for s5'), findsOneWidget);
      expect(find.text('test prompt for s6'), findsNothing);
      expect(
        find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
        findsOneWidget,
      );
    });

    testWidgets('uses current Project name and stable id for grouped paging', (
      tester,
    ) async {
      await _useGroupedLayout();
      String? requestedProject;
      const workspace = SessionWorkspaceInfo(
        kind: 'project',
        projectId: 'flutter-apps',
        projectName: 'Old Project name',
        rootPaths: ['/workspace/ccpocket', '/workspace/api'],
      );
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [
            for (var i = 1; i <= 6; i++)
              _session(
                id: 'custom-$i',
                projectPath: '/workspace/ccpocket',
                workspace: workspace,
              ),
          ],
          workspaceProjects: const [
            WorkspaceProject(
              id: 'flutter-apps',
              name: 'Flutter apps',
              rootPaths: ['/workspace/ccpocket', '/workspace/api'],
              createdAt: '',
              updatedAt: '',
            ),
          ],
          onLoadMoreProject: (value) => requestedProject = value,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(find.text('Old Project name'), findsNothing);
      expect(find.text('Flutter apps'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Old Project name'), findsNothing);
      expect(find.text('Flutter apps'), findsWidgets);
      final showMore = find.byKey(
        const ValueKey('project_show_more_project:flutter-apps'),
      );
      expect(showMore, findsOneWidget);
      tester.widget<InkWell>(showMore).onTap!();
      expect(requestedProject, 'project:flutter-apps');
    });

    testWidgets(
      'shows expanded project sessions after display limit increases',
      (tester) async {
        await _useGroupedLayout();
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: [for (var i = 1; i <= 6; i++) _session(id: 's$i')],
            exhaustedProjectPaths: const {'/home/user/project-a'},
            projectSessionDisplayLimits: const {'/home/user/project-a': 25},
            isInitialLoading: false,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump();

        expect(find.text('test prompt for s6'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
          findsNothing,
        );
      },
    );

    testWidgets('ungrouped toggle reveals loaded sessions and persists', (
      tester,
    ) async {
      await _useGroupedLayout();
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [for (var i = 1; i <= 6; i++) _session(id: 's$i')],
          exhaustedProjectPaths: const {'/home/user/project-a'},
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(find.text('test prompt for s6'), findsNothing);
      expect(
        find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('recent_display_settings_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recent_layout_list')));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(SegmentedButton<bool>))).pop();
      await tester.pumpAndSettle();

      expect(
        find.text('test prompt for s6', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
        findsNothing,
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('session_list_group_recent_sessions'), isFalse);
    });

    testWidgets('ungrouped mode uses global load more pagination', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          hasMoreSessions: true,
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('recent_display_settings_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recent_layout_list')));
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(SegmentedButton<bool>))).pop();
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('load_more_button')), findsOneWidget);
    });

    testWidgets('hides project Show more when project is exhausted', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          exhaustedProjectPaths: const {'/home/user/project-a'},
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
        findsNothing,
      );
    });

    testWidgets(
      'uses global load more instead of project Show more in filter',
      (tester) async {
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: [_session(id: 's1')],
            currentProjectFilter: '/home/user/project-a',
            hasMoreSessions: true,
            isInitialLoading: false,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const ValueKey('project_show_more_/home/user/project-a')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('load_more_button')), findsOneWidget);
      },
    );

    testWidgets('shows skeleton below running sessions when '
        'isInitialLoading is true', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          sessions: [_runningSession(id: 'r1')],
          recentSessions: const [],
          isInitialLoading: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // Running session section should be visible
      expect(find.text('Running'), findsAtLeast(1));
      // Skeleton should show for recent sessions section
      expect(find.byType(SessionListSkeleton), findsOneWidget);
      expect(find.text('Recent Sessions'), findsOneWidget);
    });

    testWidgets('shows real recent sessions (not skeleton) below running '
        'sessions when loaded', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          sessions: [_runningSession(id: 'r1')],
          recentSessions: [_session(id: 's1')],
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // Running section visible
      expect(find.text('Running'), findsAtLeast(1));
      // No skeleton
      expect(find.byType(SessionListSkeleton), findsNothing);
      // Real recent session visible
      expect(find.text('test prompt for s1'), findsOneWidget);
    });

    testWidgets(
      'shows pending resume under Running and hides matching Recent',
      (tester) async {
        await tester.pumpWidget(
          _buildHomeContent(
            offlinePendingActions: [
              OfflinePendingAction(
                id: 'pending-resume-s1',
                kind: OfflinePendingActionKind.resume,
                projectPath: '/home/user/project-a',
                provider: 'claude',
                sessionId: 's1',
                createdAt: DateTime.utc(2026, 1, 1),
              ),
            ],
            recentSessions: [
              _session(id: 's1'),
              _session(id: 's2'),
            ],
            isInitialLoading: false,
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pump();

        expect(find.text('Running'), findsOneWidget);
        expect(find.text('Resume pending'), findsOneWidget);
        expect(find.text('test prompt for s1'), findsNothing);
        expect(find.text('test prompt for s2'), findsOneWidget);
      },
    );

    testWidgets('labels an accepted resume as restoring', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          offlinePendingActions: [
            OfflinePendingAction(
              id: 'processing-resume-s1',
              kind: OfflinePendingActionKind.resume,
              state: OfflinePendingActionState.processing,
              canCancel: false,
              projectPath: '/home/user/project-a',
              provider: 'codex',
              sessionId: 's1',
              createdAt: DateTime.utc(2026, 1, 1),
            ),
          ],
          recentSessions: [_session(id: 's1')],
          isInitialLoading: false,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(find.text('Restoring'), findsOneWidget);
      expect(
        find.text('Sessions with many images may take longer'),
        findsOneWidget,
      );
      expect(find.text('Loading session history'), findsOneWidget);
      expect(find.text('Processing on your Mac or PC'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pending_session_cancel_button')),
        findsNothing,
      );
    });

    testWidgets('shows skeleton while loading even if recent sessions exist', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          isInitialLoading: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      // While loading, skeleton should be preferred over stale cards.
      expect(find.byType(SessionListSkeleton), findsOneWidget);
      expect(find.text('test prompt for s1'), findsNothing);
    });

    testWidgets('shows macOS native app banner when requested', (tester) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          showMacOSNativeAppBanner: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('macos_native_app_banner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('macos_native_app_banner_open_button')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('macos_native_app_banner_dismiss_button')),
        findsOneWidget,
      );
    });

    testWidgets('calls dismiss callback from macOS native app banner', (
      tester,
    ) async {
      var dismissed = false;
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          showMacOSNativeAppBanner: true,
          onDismissMacOSNativeAppBanner: () => dismissed = true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey('macos_native_app_banner_dismiss_button')),
      );

      expect(dismissed, isTrue);
    });
  });

  group('HomeContent recent filters', () {
    Future<void> useListLayout() async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('session_list_group_recent_sessions', false);
    }

    testWidgets('list mode shows pinned sessions first even when the pin '
        'was stored with another project path', (tester) async {
      await useListLayout();
      final now = DateTime.now().toUtc();
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [
            _session(id: 'recent', modified: now.toIso8601String()),
            _session(
              id: 'old-pinned',
              projectPath: '/repo',
              modified: '2024-01-01T00:00:00Z',
            ),
          ],
          pinnedSessionKeys: {
            sessionPinKey(
              provider: 'claude',
              projectPath: '/repo/.worktrees/feature',
              sessionId: 'old-pinned',
            ),
          },
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('recent_pinned_section')), findsOne);
      expect(
        tester.getTopLeft(find.text('test prompt for old-pinned')).dy,
        lessThan(tester.getTopLeft(find.text('test prompt for recent')).dy),
      );
      // The unpinned session sits under a "Today" date header.
      expect(find.text('Today'), findsOneWidget);
    });

    for (final grouped in [true, false]) {
      testWidgets('newest first keeps pin icons (grouped=$grouped)', (
        tester,
      ) async {
        if (!grouped) await useListLayout();
        final now = DateTime.now().toUtc();
        await tester.pumpWidget(
          _buildHomeContent(
            prioritizePinnedRecentSessions: false,
            recentSessions: [
              _session(
                id: 'old-pinned',
                projectPath: '/repo',
                modified: '2024-01-01T00:00:00Z',
              ),
              _session(
                id: 'recent',
                projectPath: '/repo',
                modified: now.toIso8601String(),
              ),
            ],
            pinnedSessionKeys: {
              sessionPinKey(
                provider: 'claude',
                projectPath: '/repo/.worktrees/feature',
                sessionId: 'old-pinned',
              ),
            },
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('recent_pinned_section')),
          findsNothing,
        );
        expect(
          tester.getTopLeft(find.text('test prompt for old-pinned')).dy,
          greaterThan(
            tester.getTopLeft(find.text('test prompt for recent')).dy,
          ),
        );
        expect(find.byIcon(Icons.push_pin), findsOneWidget);
      });
    }
    testWidgets('list mode shows only the time under a date header and '
        'keeps the date on pinned cards', (tester) async {
      await useListLayout();
      // Local times in a past year, so the date label is always y/M/d.
      final dated = DateTime(2020, 3, 4, 9, 5);
      final pinned = DateTime(2020, 5, 6, 7, 8);
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [
            _session(id: 'pinned', modified: pinned.toIso8601String()),
            _session(id: 'dated', modified: dated.toIso8601String()),
          ],
          pinnedSessionKeys: {
            sessionPinKey(
              provider: 'claude',
              projectPath: '/repo',
              sessionId: 'pinned',
            ),
          },
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('recent_date_header_2020-3-4')),
        findsOne,
      );
      expect(find.text('09:05'), findsOneWidget);
      expect(find.text('2020/3/4'), findsNothing);
      expect(find.text('2020/5/6'), findsOneWidget);
      expect(find.text('07:08'), findsNothing);
    });

    testWidgets('list mode keeps load more on an empty page that has more', (
      tester,
    ) async {
      await useListLayout();
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: const [],
          accumulatedProjectPaths: const {'/w/a'},
          searchQuery: 'needle',
          hasMoreSessions: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No sessions match the current filters'), findsOne);
      expect(find.byKey(const ValueKey('load_more_button')), findsOneWidget);
    });

    testWidgets('keeps an empty favorite project group in grouped mode', (
      tester,
    ) async {
      await _useGroupedLayout();
      String? requested;
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          workspaceProjects: const [
            WorkspaceProject(
              id: 'fav',
              name: 'Favorite Project',
              rootPaths: ['/workspace/fav'],
              createdAt: '2026-09-01T00:00:00Z',
              updatedAt: '2026-09-01T00:00:00Z',
            ),
          ],
          pinnedProjectPaths: const {'project:fav'},
          onLoadMoreProject: (value) => requested = value,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      final showMore = find.byKey(
        const ValueKey('project_show_more_project:fav'),
      );
      expect(showMore, findsOneWidget);
      expect(
        tester.getTopLeft(showMore).dy,
        lessThan(tester.getTopLeft(find.text('test prompt for s1')).dy),
      );
      tester.widget<InkWell>(showMore).onTap!();
      expect(requested, 'project:fav');
    });

    testWidgets('shows where a search matched and highlights the query', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [
            _session(
              id: 'hit',
              searchMatch: const RecentSessionSearchMatch(
                field: RecentSessionSearchField.content,
                snippet: 'fixed the needle crash',
              ),
            ),
          ],
          searchQuery: 'needle',
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('recent_session_match_hit')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Matched: Conversation', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('the showing-hidden chip sits right after the pin chip', (
      tester,
    ) async {
      var hidden = 0;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: SessionFilterBar(
              filters: const RecentSessionFilters(),
              supportsAdvancedFilters: true,
              providerFilter: ProviderFilter.all,
              onProviderSelected: (_) {},
              projects: const [],
              onOpenProjectPicker: () {},
              prioritizePinned: true,
              onPinModeSelected: (_) {},
              onDateFilterChanged: (_) {},
              onPickCustomDateRange: () {},
              advancedCount: 0,
              onOpenAdvancedSearch: () {},
              showingHiddenProjects: true,
              onHideHiddenProjects: () => hidden++,
            ),
          ),
        ),
      );
      double x(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dx;
      expect(
        x('recent_pinned_only_chip'),
        lessThan(x('showing_hidden_projects_chip')),
      );
      expect(
        x('showing_hidden_projects_chip'),
        lessThan(x('project_filter_chip')),
      );
      await tester.tap(
        find.byKey(const ValueKey('showing_hidden_projects_chip')),
      );
      expect(hidden, 1);
    });

    testWidgets(
      'session type filter defaults to Manual only without active clear state',
      (tester) async {
        RecentOrigin? selected;
        Widget buildBar(RecentOrigin origin, {VoidCallback? onClear}) =>
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('ja'),
              theme: AppTheme.darkTheme,
              home: Scaffold(
                body: SessionFilterBar(
                  origin: origin,
                  supportsOrigin: true,
                  onOriginSelected: (value) => selected = value,
                  filters: const RecentSessionFilters(),
                  supportsAdvancedFilters: true,
                  providerFilter: ProviderFilter.all,
                  onProviderSelected: (_) {},
                  projects: const [],
                  onOpenProjectPicker: () {},
                  prioritizePinned: true,
                  onPinModeSelected: (_) {},
                  onDateFilterChanged: (_) {},
                  onPickCustomDateRange: () {},
                  advancedCount: 0,
                  onOpenAdvancedSearch: () {},
                  onClearFilters: onClear,
                ),
              ),
            );

        await tester.pumpWidget(buildBar(RecentOrigin.manual));
        expect(find.text('手動のみ'), findsOneWidget);
        expect(find.byTooltip('セッション種別'), findsOneWidget);
        expect(find.byKey(const ValueKey('clear_filters_chip')), findsNothing);
        double x(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dx;
        expect(x('project_filter_chip'), lessThan(x('recent_origin_filter')));

        await tester.tap(find.byKey(const ValueKey('recent_origin_filter')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('すべて'));
        await tester.pumpAndSettle();
        expect(selected, RecentOrigin.all);

        await tester.pumpWidget(buildBar(RecentOrigin.all, onClear: () {}));
        expect(find.text('すべて'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('clear_filters_chip')),
          findsOneWidget,
        );
        expect(x('recent_origin_filter'), lessThan(x('project_filter_chip')));
      },
    );

    testWidgets('pinned, project, AI tool and period come in that order with '
        'short labels; search and display settings live in the header', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1600, 2400);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          supportsAdvancedFilters: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      double x(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dx;
      expect(x('recent_pinned_only_chip'), lessThan(x('project_filter_chip')));
      expect(x('project_filter_chip'), lessThan(x('provider_filter_chip')));
      expect(x('provider_filter_chip'), lessThan(x('period_filter_chip')));
      expect(find.text('Project'), findsOneWidget);
      expect(find.text('AI tool'), findsOneWidget);
      expect(find.text('Period'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('recent_pinned_only_chip')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('recent_pinned_only_chip')));
      await tester.pumpAndSettle();
      expect(find.text('Pinned first'), findsOneWidget);
      expect(find.text('Pinned only'), findsOneWidget);
      await tester.tap(find.text('Newest first'));
      await tester.pumpAndSettle();
      expect(cubit.state.prioritizePinnedRecentSessions, isFalse);
      // No inline search field and no advanced chip without conditions.
      expect(find.byKey(const ValueKey('search_field')), findsNothing);
      expect(find.byKey(const ValueKey('advanced_search_chip')), findsNothing);
      expect(
        find.byKey(const ValueKey('recent_grouping_toggle')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('search_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('advanced_search_query')), findsOne);
    });

    testWidgets('shows the advanced chip while a keyword is set', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          searchQuery: 'needle',
          supportsAdvancedFilters: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('advanced_search_chip')),
        100,
        scrollable: find
            .descendant(
              of: find.byType(SessionFilterBar),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Advanced 1'), findsOneWidget);
    });

    testWidgets('project picker supports multi-select with favorites', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1600);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _buildHomeContent(
          recentSessions: [_session(id: 's1')],
          accumulatedProjectPaths: const {'/w/a', '/w/b', '/w/c'},
          pinnedProjectPaths: const {'/w/a', '/w/b'},
          supportsAdvancedFilters: true,
          cubit: cubit,
          draftService: draftService,
          revenueCatService: revenueCatService,
          supportBannerService: supportBannerService,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('project_filter_chip')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('project_picker_select_favorites')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('project_picker_apply')));
      await tester.pumpAndSettle();

      expect(cubit.state.filters.projectKeys, {'/w/a', '/w/b'});
    });

    testWidgets(
      'hides advanced and clear chips when searchContent/dateField are inactive',
      (tester) async {
        tester.view.physicalSize = const Size(1600, 2400);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: [_session(id: 's1')],
            supportsAdvancedFilters: true,
            filters: const RecentSessionFilters(
              dateField: RecentDateField.created,
              searchContent: true,
            ),
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('advanced_search_chip')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('clear_filters_chip')), findsNothing);

        // Once paired with a keyword and period, both count toward Advanced.
        await tester.pumpWidget(
          _buildHomeContent(
            recentSessions: [_session(id: 's1')],
            searchQuery: 'needle',
            supportsAdvancedFilters: true,
            filters: const RecentSessionFilters(
              dateFilter: RecentDateFilter(RecentDatePreset.today),
              dateField: RecentDateField.created,
              searchContent: true,
            ),
            cubit: cubit,
            draftService: draftService,
            revenueCatService: revenueCatService,
            supportBannerService: supportBannerService,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('advanced_search_chip')),
          findsOneWidget,
        );
        // keyword + searchContent + created dateField = 3
        expect(find.text('Advanced 3'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('clear_filters_chip')),
          findsOneWidget,
        );
      },
    );
  });
}
