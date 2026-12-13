import 'package:ccpocket/features/bots/bot_avatar.dart';
import 'package:ccpocket/features/bots/bot_list.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/bot_ui.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/l10n/app_localizations_en.dart';
import 'package:ccpocket/l10n/app_localizations_ja.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

BotProfile _profile({
  String id = 'bot',
  String name = 'Mugi',
  String provider = 'codex',
  bool calling = false,
  String? error,
  bool waiting = false,
  bool busy = false,
  String? unread,
  int workers = 0,
  int pending = 0,
  int watchCount = 0,
  List<String> projectIds = const ['project'],
}) => BotProfile({
  'id': id,
  'version': 1,
  'name': name,
  'provider': provider,
  'projectIds': projectIds,
  'calling': calling,
  'error': ?error,
  'waiting': waiting,
  'busy': busy,
  'unread': ?unread,
  'workers': workers,
  'pending': pending,
  'watchCount': watchCount,
});

class _TestBotCubit extends BotCubit {
  _TestBotCubit(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  void setBots(
    List<BotProfile> bots, {
    List<BotProject>? projects,
    bool canCall = true,
  }) {
    emit(
      state.copyWith(
        loaded: true,
        supported: true,
        canCall: canCall,
        canWatch: true,
        display: BotDisplay.stories,
        bots: bots,
        projects:
            projects ??
            [
              BotProject({
                'id': 'project',
                'name': 'App',
                'roots': ['/root/app'],
              }),
            ],
      ),
    );
  }

  BotJson? sent;

  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    sent = {'op': op, 'botId': id, ...args};
    return {};
  }

  @override
  Future<void> load(String id) async {}

  @override
  Future<void> refresh() async {}
}

Widget _wrap(
  _TestBotCubit cubit,
  Widget child, {
  Locale locale = const Locale('ja'),
}) => RepositoryProvider<BridgeService>.value(
  value: cubit.bridge as BridgeService,
  child: BlocProvider<BotCubit>.value(
    value: cubit,
    child: MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: AppTheme.darkTheme,
      home: Scaffold(body: child),
    ),
  ),
);

Finder _key(String value) => find.byKey(ValueKey(value));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late BridgeService bridge;
  late _TestBotCubit cubit;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    bridge = BridgeService();
    cubit = _TestBotCubit(bridge, await SharedPreferences.getInstance());
  });

  tearDown(() async {
    await cubit.close();
    bridge.dispose();
  });

  testWidgets('keeps interruption details and worker links in Bots', (
    tester,
  ) async {
    cubit.setBots([
      BotProfile({
        'id': 'issue',
        'name': 'PdM',
        'version': 1,
        'provider': 'codex',
        'error': 'interrupted',
        'interruptedReason': 'bridge_restart',
        'issueToken': 'snapshot',
        'workerIssueId': 'operation',
        'workerIssueStatus': 'unknown',
      }),
    ]);
    await tester.pumpWidget(_wrap(cubit, const BotStories(embedded: false)));
    expect(find.text('要確認'), findsOneWidget);
    expect(find.byIcon(Icons.priority_high_rounded), findsNothing);
    expect(_key('worker_issue_issue'), findsNothing);
    await tester.pumpWidget(_wrap(cubit, const BotsScreen()));
    expect(find.textContaining('Bridge の再起動'), findsOneWidget);
    expect(_key('worker_issue_issue'), findsOneWidget);
    await tester.tap(_key('bot_dismiss_issue_issue'));
    await tester.pump();
    expect(cubit.sent, {
      'op': 'dismissIssue',
      'botId': 'issue',
      'token': 'snapshot',
    });
    expect(find.byType(BotsScreen), findsOneWidget);
  });

  group('botStoryStatus priority', () {
    test(
      'follows calling > error > waiting > busy > unread > ready (ja/en)',
      () {
        final ja = AppLocalizationsJa();
        final en = AppLocalizationsEn();

        final allActive = _profile(
          calling: true,
          error: 'timeout',
          waiting: true,
          busy: true,
          unread: 'msg-1',
        );
        expect(botStoryStatus(ja, allActive), '通話中');
        expect(botStoryStatus(en, allActive), 'In call');

        final errBot = _profile(
          error: 'timeout',
          waiting: true,
          busy: true,
          unread: 'msg-1',
        );
        expect(botStoryStatus(ja, errBot), '要確認');
        expect(botStoryStatus(en, errBot), 'Check status');

        final waitBot = _profile(waiting: true, busy: true, unread: 'msg-1');
        expect(botStoryStatus(ja, waitBot), '確認待ち');
        expect(botStoryStatus(en, waitBot), 'Review needed');

        final busyBot = _profile(busy: true, unread: 'msg-1');
        expect(botStoryStatus(ja, busyBot), '作業中');
        expect(botStoryStatus(en, busyBot), 'Working');

        final unreadBot = _profile(unread: 'msg-1');
        expect(botStoryStatus(ja, unreadBot), '未読');
        expect(botStoryStatus(en, unreadBot), 'Unread');

        final readyBot = _profile();
        expect(botStoryStatus(ja, readyBot), '待機中');
        expect(botStoryStatus(en, readyBot), 'Ready');

        final emptyStrings = _profile(error: '', unread: '');
        expect(botStoryStatus(ja, emptyStrings), '待機中');
        expect(botStoryStatusEmphasized(emptyStrings), isFalse);
      },
    );
  });

  group('BotStories', () {
    testWidgets(
      'shows prioritized status labels and semantic colors for all bots',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(800, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        cubit.setBots([
          _profile(
            id: 'call',
            name: 'CallBot',
            calling: true,
            error: 'timeout',
          ),
          _profile(id: 'err', name: 'ErrBot', error: 'timeout', waiting: true),
          _profile(id: 'wait', name: 'WaitBot', waiting: true, busy: true),
          _profile(id: 'busy', name: 'BusyBot', busy: true, unread: 'm1'),
          _profile(id: 'unread', name: 'UnreadBot', unread: 'm1'),
          _profile(id: 'ready', name: 'ReadyBot'),
        ]);

        await tester.pumpWidget(_wrap(cubit, const BotStories(embedded: true)));
        await tester.pumpAndSettle();

        final element = tester.element(find.byType(BotStories));
        final colors = Theme.of(element).colorScheme;
        final secondary = botSecondaryText(element);

        Text statusText(String id) =>
            tester.widget<Text>(_key('bot_story_status_$id'));

        expect(statusText('call').data, '通話中');
        expect(statusText('call').style?.color, colors.primary);

        expect(statusText('err').data, '要確認');
        expect(statusText('err').style?.color, secondary);

        expect(statusText('wait').data, '確認待ち');
        expect(statusText('wait').style?.color, colors.tertiary);

        expect(statusText('busy').data, '作業中');
        expect(statusText('busy').style?.color, colors.primary);

        expect(statusText('unread').data, '未読');
        expect(statusText('unread').style?.color, colors.primary);
        expect(find.text('未読の報告'), findsNothing);
        // Full unread semantics remain intact on the story widget.
        expect(
          tester
              .widget<Tooltip>(
                find.descendant(
                  of: _key('bot_story_unread'),
                  matching: find.byType(Tooltip),
                ),
              )
              .message,
          'UnreadBot · 未読の報告',
        );

        expect(statusText('ready').data, '待機中');
        expect(statusText('ready').style?.color, secondary);

        // Action stories have no status line and keep aligned avatar baselines.
        final botAvatarRect = tester.getRect(
          find.descendant(
            of: _key('bot_story_ready'),
            matching: find.byType(BotAvatar),
          ),
        );
        final allAvatarRect = tester.getRect(
          find.descendant(
            of: _key('bot_story_all'),
            matching: find.byType(BotActionAvatar),
          ),
        );
        final callAvatarRect = tester.getRect(
          find.descendant(
            of: _key('bot_story_call'),
            matching: find.byType(BotActionAvatar),
          ),
        );
        expect(allAvatarRect.top, botAvatarRect.top);
        expect(allAvatarRect.bottom, botAvatarRect.bottom);
        expect(callAvatarRect.top, botAvatarRect.top);
        expect(callAvatarRect.bottom, botAvatarRect.bottom);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'keeps story slot rect parity and avoids overflow at 2x text scale on narrow screen',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        cubit.setBots(const []);
        await tester.pumpWidget(_wrap(cubit, const BotStories(embedded: true)));
        await tester.pumpAndSettle();

        final emptyRect = tester.getRect(_key('bot_first'));
        expect(find.bySemanticsLabel('Bot を作成'), findsOneWidget);
        expect(tester.takeException(), isNull);

        cubit.setBots([_profile(id: 'b1', name: 'Mugi', waiting: true)]);
        await tester.pumpAndSettle();

        expect(tester.getRect(_key('bot_story_b1')), emptyRect);
        expect(_key('bot_story_status_b1'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('BotCard metadata badges', () {
    testWidgets(
      'shows workers, pending and watchCount badges only when > 0 and emphasizes waiting pending',
      (tester) async {
        cubit.setBots([
          _profile(id: 'plain', name: 'Plain'),
          _profile(
            id: 'active',
            name: 'Active',
            workers: 2,
            pending: 3,
            watchCount: 4,
            waiting: true,
          ),
          _profile(
            id: 'queued',
            name: 'Queued',
            pending: 1,
            watchCount: 2,
            waiting: false,
          ),
        ]);

        await tester.pumpWidget(_wrap(cubit, const BotsScreen()));
        await tester.pumpAndSettle();

        // Plain bot shows no count badges.
        expect(_key('bot_card_workers_plain'), findsNothing);
        expect(_key('bot_card_pending_plain'), findsNothing);
        expect(_key('bot_card_watches_plain'), findsNothing);

        final element = tester.element(find.byType(BotsScreen));
        final colors = Theme.of(element).colorScheme;
        final secondary = botSecondaryText(element);

        // Active waiting bot shows all three badges, with primary-emphasized pending.
        expect(_key('bot_card_workers_active'), findsOneWidget);
        expect(_key('bot_card_pending_active'), findsOneWidget);
        expect(_key('bot_card_watches_active'), findsOneWidget);

        final activePendingTooltip = tester.widget<Tooltip>(
          find.descendant(
            of: _key('bot_card_pending_active'),
            matching: find.byType(Tooltip),
          ),
        );
        expect(activePendingTooltip.message, '進行中の依頼 3');
        final activePendingIcon = tester.widget<Icon>(
          find.descendant(
            of: _key('bot_card_pending_active'),
            matching: find.byType(Icon),
          ),
        );
        expect(activePendingIcon.icon, Icons.pending_actions_rounded);
        expect(activePendingIcon.color, colors.primary);
        final activePendingText = tester.widget<Text>(
          find.descendant(
            of: _key('bot_card_pending_active'),
            matching: find.byType(Text),
          ),
        );
        expect(activePendingText.data, '3');
        expect(activePendingText.style?.color, colors.primary);

        final activeWatchesTooltip = tester.widget<Tooltip>(
          find.descendant(
            of: _key('bot_card_watches_active'),
            matching: find.byType(Tooltip),
          ),
        );
        expect(activeWatchesTooltip.message, 'スケジュール 4');
        final activeWatchesIcon = tester.widget<Icon>(
          find.descendant(
            of: _key('bot_card_watches_active'),
            matching: find.byType(Icon),
          ),
        );
        expect(activeWatchesIcon.icon, Icons.event_repeat_rounded);

        // Non-waiting bot with pending shows subtle color.
        final queuedPendingIcon = tester.widget<Icon>(
          find.descendant(
            of: _key('bot_card_pending_queued'),
            matching: find.byType(Icon),
          ),
        );
        expect(queuedPendingIcon.color, secondary);
        expect(_key('bot_card_workers_queued'), findsNothing);
        expect(_key('bot_card_watches_queued'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'handles narrow screens and 2x text scale with all badges without overflow',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(300, 650);
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        cubit.setBots(
          [
            _profile(
              id: 'dense',
              name: 'Dense Bot With Very Long Name',
              workers: 12,
              pending: 9,
              watchCount: 15,
              waiting: true,
              projectIds: const ['p1', 'p2'],
            ),
          ],
          projects: [
            BotProject({
              'id': 'p1',
              'name': 'Very Long Project Alpha',
              'roots': ['/root/alpha'],
            }),
            BotProject({
              'id': 'p2',
              'name': 'Very Long Project Beta',
              'roots': ['/root/beta'],
            }),
          ],
        );

        await tester.pumpWidget(_wrap(cubit, const BotsScreen()));
        await tester.pumpAndSettle();

        expect(_key('bot_card_workers_dense'), findsOneWidget);
        expect(_key('bot_card_pending_dense'), findsOneWidget);
        expect(_key('bot_card_watches_dense'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
