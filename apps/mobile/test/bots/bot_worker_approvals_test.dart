import 'dart:convert';

import 'package:ccpocket/features/bots/bot_chat.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/bots/state/bot_state.dart';
import 'package:ccpocket/features/session_list/state/session_list_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/session_card.dart';
import 'package:ccpocket/widgets/session_card/header_widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

BotJson _worker(
  String id, {
  String tool = 'Bash',
  String request = 'shared',
  BotJson? input,
  String owner = 'bot',
}) => {
  'id': id,
  'provider': id == 'c' ? 'antigravity' : 'codex',
  'claudeSessionId': 'thread-$id',
  'projectPath': '/app',
  'status': 'waiting_approval',
  'botOrigin': {'botId': owner, 'operationId': 'start-$id'},
  'pendingPermission': {
    'toolName': tool,
    'toolUseId': request,
    'input': input ?? {'command': 'run $id'},
  },
};

BotJson _operation(String id, String sessionId, String? conversationId) => {
  'id': id,
  'createdAt': 1,
  'updatedAt': 2,
  'status': 'sent',
  'live': true,
  'action': {'kind': 'send', 'prompt': 'Review code', 'targetId': sessionId},
  'target': {
    'sessionId': sessionId,
    'provider': 'codex',
    'name': 'Review',
    'conversationId': conversationId,
    'projectId': 'p',
    'projectName': 'App',
    'checkedAt': 1,
  },
};

class _Bots extends BotCubit {
  _Bots(BridgeService bridge, SharedPreferences prefs)
    : super(
        bridge,
        prefs,
        () => bridge.protocolCompatibility == null
            ? null
            : bridge.botCapabilities,
      );
  final chat = <BotJson>[];
  void show({
    List<String> ids = const ['a', 'b', 'c'],
    String? unowned,
    String? workerStatus,
    List<BotJson> operations = const [],
  }) {
    final thread = BotThread({
      'supportsChatFiles': true,
      'bot': {
        'id': 'bot',
        'name': 'Mugi',
        'version': 1,
        'provider': 'codex',
        'projectIds': ['p'],
      },
      'operations': operations,
      'targets': [
        for (final id in ids)
          {
            'sessionId': id,
            'provider': id == 'c' ? 'antigravity' : 'codex',
            'conversationId': 'thread-$id',
            'projectId': 'p',
            'projectName': 'App',
            'name': 'Worker $id',
            'checkedAt': 10,
            'owned': id != unowned,
            if (workerStatus != null) ...{
              'canSend': true,
              'status': workerStatus,
            },
          },
      ],
      'messages': [
        {'id': 'hello', 'role': 'reply', 'at': 1, 'text': 'Existing chat'},
      ],
    });
    emit(
      BotState(
        display: BotDisplay.stories,
        supported: true,
        loaded: true,
        bots: [thread.bot],
        threads: {'bot': thread},
      ),
    );
  }

  @override
  Future<void> load(String id) async {}
  @override
  Future<void> refresh() async {}
  @override
  Future<BotJson> send(String op, {String? id, BotJson args = const {}}) async {
    chat.add({'op': op, ...args});
    return {};
  }
}

Finder key(String id) => find.byKey(ValueKey(id));

void main() {
  late WebSocket server;
  late BridgeService bridge;
  late _Bots bots;
  late ActiveSessionsCubit sessions;
  final actions = <BotJson>[];

  late SessionListCubit listing;
  var initialized = false;
  setUp(() {
    initialized = false;
  });
  Future<void> initialize() async {
    initialized = true;
    SharedPreferences.setMockInitialValues({});
    actions.clear();
    bridge = BridgeService(
      channelFactory: (_) {
        final (client, peer) = fakes();
        server = peer;
        peer.events.listen((event) {
          if (event is TextDataReceived) {
            final data = jsonDecode(event.text) as BotJson;
            if (data['type'] == 'list_recent_sessions') {
              peer.sendText(
                jsonEncode({
                  'type': 'recent_sessions',
                  'sessions': [],
                  'hasMore': false,
                  'offset': 0,
                  'requestId': data['requestId'],
                  'requestScope': data['requestScope'],
                }),
              );
            }
            if (data['type'] == 'bot_request' &&
                data['command']['op'] == 'notifications') {
              peer.sendText(
                jsonEncode({
                  'type': 'bot_response',
                  'requestId': data['requestId'],
                  'result': {},
                }),
              );
            }
            if ({
              'approve',
              'approve_always',
              'reject',
              'answer',
            }.contains(data['type'])) {
              actions.add(data);
            }
          }
        });
        return AdapterWebSocketChannel(client);
      },
    );
    listing = SessionListCubit(bridge: bridge);
    sessions = ActiveSessionsCubit(bridge.sessions, bridge.sessionList);
    bots = _Bots(bridge, await SharedPreferences.getInstance());
  }

  tearDown(() async {
    await listing.close();
    await bots.close();
    await sessions.close();
    bridge.dispose();
  });
  void publish(List<BotJson> rows) => server.sendText(
    jsonEncode({
      'type': 'session_list',
      'protocolCapabilities': ['bots_v1', 'recent_session_origin_v1'],
      'sessions': rows,
    }),
  );
  Future<void> connect(List<BotJson> rows) async {
    if (!initialized) await initialize();
    bridge.connect('ws://example.invalid:8766');
    await bridge.connectionStatus.firstWhere(
      (s) => s == BridgeConnectionState.connected,
    );
    final event = bridge.sessionList.firstWhere((s) => s.isNotEmpty);
    publish(rows);
    await event;
    bots.show();
  }

  Future<void> mount(WidgetTester tester, List<BotJson> rows) async {
    final ready = connect(rows);
    await tester.pump();
    await ready;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      RepositoryProvider.value(
        value: bridge,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SessionListCubit>.value(value: listing),
            BlocProvider<BotCubit>.value(value: bots),
            BlocProvider<ActiveSessionsCubit>.value(value: sessions),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: AppTheme.darkTheme,
            home: BotChatScreen(id: 'bot', onBack: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String id) async {
    await tester.ensureVisible(key(id));
    await tester.tap(key(id));
    await tester.pumpAndSettle();
  }

  testWidgets('worker history selects this Bot by ID', (tester) async {
    await mount(tester, [_worker('a')]);
    await tap(tester, 'bot_worker_approvals');
    await tap(tester, 'worker_panel_history');
    expect(listing.state.recentOrigin.botId, 'bot');
  });

  testWidgets(
    'quick instructions match the visible worker state and stay out of approvals',
    (tester) async {
      final live = _worker('a')..remove('pendingPermission');
      live['status'] = 'running';
      await mount(tester, [live]);
      bots.show(ids: ['a'], workerStatus: 'idle');
      await tester.pumpAndSettle();
      await tap(tester, 'bot_worker_approvals');
      expect(key('bot_worker_instruct_a'), findsNothing);
      bots.show(ids: ['a'], workerStatus: 'running');
      await tester.pumpAndSettle();
      expect(key('bot_worker_instruct_a'), findsOneWidget);
      publish([_worker('a')]);
      await tester.pumpAndSettle();
      expect(key('bot_worker_instruct_a'), findsNothing);
      expect(actions, isEmpty);
    },
  );

  testWidgets(
    'panel keeps chat, attachments and send available above keyboard',
    (tester) async {
      await mount(tester, [_worker('a'), _worker('b')]);
      expect(key('bot_assignments'), findsNothing);
      expect(
        find.descendant(
          of: key('bot_worker_approvals'),
          matching: find.text('2'),
        ),
        findsOneWidget,
      );
      await tap(tester, 'bot_worker_approvals');
      await tap(tester, 'worker_review_a');
      await tap(tester, 'worker_review_b');
      expect(find.text('run b'), findsOneWidget);
      expect(find.text('run a'), findsNothing);
      await tester.enterText(key('bot_chat_input'), 'Continue');
      tester.view.viewInsets = const FakeViewPadding(bottom: 840);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(key('bot_item_hello').hitTestable(), findsOneWidget);
      expect(key('attach_image_button').hitTestable(), findsOneWidget);
      await tap(tester, 'bot_send');
      expect(bots.chat.single['op'], 'chat');
      expect(key('worker_approvals_close').hitTestable(), findsOneWidget);
      await tap(tester, 'worker_approvals_close');
      expect(actions, isEmpty);
      expect(find.byTooltip('Awaiting approval · 2'), findsOneWidget);
    },
  );

  testWidgets(
    'worker cards keep reply links with their conversation in a narrow panel',
    (tester) async {
      await mount(tester, [
        for (final id in ['a', 'b'])
          {
            ..._worker(id),
            'name': 'Review',
            'pendingPermission': null,
            'status': id == 'a' ? 'idle' : 'running',
            'lastMessage': 'Update from $id',
          },
      ]);
      bots.show(
        ids: ['a', 'b'],
        operations: [
          _operation('reply', 'previous-b', 'thread-b'),
          _operation('stale', 'a', 'another-thread'),
        ],
      );
      await tester.binding.setSurfaceSize(const Size(320, 640));
      await tester.enterText(key('bot_chat_input'), 'Keep draft');
      await tester.pumpAndSettle();
      await tap(tester, 'bot_worker_approvals');
      final cards = find.byType(RunningSessionCard);
      expect(cards, findsNWidgets(2));
      final second = find.ancestor(of: key('worker_review_b'), matching: cards);
      expect(
        find.descendant(of: second, matching: find.text('Review')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: second, matching: find.text('Update from b')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: second, matching: find.text('Running')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: second, matching: find.text('App')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: second, matching: key('bot_pending_reply')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: cards, matching: key('bot_pending_stale')),
        findsNothing,
      );
      expect(key('bot_pending_stale'), findsOneWidget);
      expect(key('running_session_pin_b_button'), findsNothing);
      expect(key('bot_origin_start-b'), findsNothing);
      expect(
        tester
            .widgetList<SessionProjectBadge>(
              find.descendant(
                of: cards,
                matching: find.byType(SessionProjectBadge),
              ),
            )
            .every((badge) => badge.heroTag == null),
        isTrue,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 750);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: second,
          matching: find.text('Awaiting reply · Review · b'),
        ),
        findsOneWidget,
      );
      await Scrollable.ensureVisible(
        tester.element(key('bot_pending_reply')),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(key('bot_pending_reply'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<(String, String?)>(('timeline', 'reply'))),
        findsOneWidget,
      );
      expect(key('worker_approvals_close'), findsNothing);
      expect(key('bot_latest').hitTestable(), findsOneWidget);
      expect(find.text('Keep draft'), findsOneWidget);
      expect(key('bot_send').hitTestable(), findsOneWidget);
      expect(actions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'idle worker uses its session name and excludes unowned targets',
    (tester) async {
      await mount(tester, [
        {
          ..._worker('a'),
          'name': 'Live name',
          'status': 'idle',
          'pendingPermission': null,
        },
      ]);
      bots.show(ids: ['a', 'b'], unowned: 'b');
      await tester.pumpAndSettle();
      await tap(tester, 'bot_worker_approvals');
      expect(find.text('Live name'), findsOneWidget);
      expect(key('worker_review_b'), findsNothing);
      expect(key('worker_approve'), findsNothing);
      await tap(tester, 'worker_approvals_close');
      bots.show(ids: []);
      await tester.pumpAndSettle();
      expect(key('bot_worker_approvals'), findsNothing);
    },
  );

  testWidgets('same-name cards identify the session before and during review', (
    tester,
  ) async {
    await mount(tester, [
      for (final id in ['a', 'b']) {..._worker(id), 'name': 'Shared name'},
    ]);
    await tap(tester, 'bot_worker_approvals');
    expect(find.text('a'), findsOneWidget);
    expect(find.text('b'), findsOneWidget);
    await tap(tester, 'worker_review_b');
    expect(find.text('b · /app'), findsOneWidget);
    await tap(tester, 'worker_approve');
    expect(actions.single['sessionId'], 'b');
  });

  testWidgets(
    'a reconnect requires selecting a pending review again without reporting expiry',
    (tester) async {
      await mount(tester, [_worker('a')]);
      await tap(tester, 'bot_worker_approvals');
      final previous = bots.workerApprovals('bot').single;
      expect(key('worker_approve'), findsOneWidget);
      bridge.suspendForBackground();
      await tester.pump();
      await tester.pump();
      expect(key('worker_approve'), findsNothing);
      expect(find.text('Expired'), findsNothing);
      final ready = connect([_worker('a')]);
      await tester.pump();
      await ready;
      await tester.pumpAndSettle();
      expect(find.text('Expired'), findsNothing);
      expect(bots.respondToWorker(previous, WorkerDecision.approve), isFalse);
      expect(key('worker_approve'), findsNothing);
      await tap(tester, 'worker_review_a');
      await tap(tester, 'worker_approve');
      expect(actions.single['sessionId'], 'a');
    },
  );

  testWidgets('a rename updates an open review without changing its request', (
    tester,
  ) async {
    await mount(tester, [
      {..._worker('a'), 'name': 'bot画面改善太郎'},
    ]);
    await tap(tester, 'bot_worker_approvals');
    expect(find.text('bot画面改善太郎'), findsOneWidget);
    publish([
      {..._worker('a'), 'name': '手動改名'},
    ]);
    await tester.pumpAndSettle();
    expect(find.text('手動改名'), findsOneWidget);
    expect(find.text('bot画面改善太郎'), findsNothing);
    await tap(tester, 'worker_approve');
    expect(actions, [
      {'type': 'approve', 'id': 'shared', 'sessionId': 'a'},
    ]);
  });

  testWidgets(
    'dismiss, send chat and answer workers out of order despite new arrivals',
    (tester) async {
      await mount(tester, [_worker('a'), _worker('b')]);
      expect(find.byTooltip('Awaiting approval · 2'), findsOneWidget);
      expect(
        find.textContaining('Existing chat', findRichText: true),
        findsOneWidget,
      );
      await tester.enterText(key('bot_chat_input'), 'Continue');
      await tester.pump();
      await tap(tester, 'bot_worker_approvals');
      await tap(tester, 'worker_review_b');
      expect(find.text('run b'), findsOneWidget);
      await tap(tester, 'worker_approvals_close');
      expect(actions, isEmpty);
      await tap(tester, 'bot_send');
      expect(bots.chat.single['op'], 'chat');
      await tap(tester, 'bot_worker_approvals');
      await tap(tester, 'worker_review_b');
      publish([_worker('c'), _worker('b'), _worker('a')]);
      await tester.pumpAndSettle();
      expect(find.text('run b'), findsOneWidget);
      await tap(tester, 'worker_approve');
      expect(actions, [
        {'type': 'approve', 'id': 'shared', 'sessionId': 'b'},
      ]);
      expect(key('worker_approve'), findsNothing);
      await tap(tester, 'worker_review_a');
      await tap(tester, 'worker_reject');
      expect(actions.last, {
        'type': 'reject',
        'id': 'shared',
        'sessionId': 'a',
      });
      await tap(tester, 'worker_approvals_close');
      expect(find.byTooltip('Awaiting approval · 1'), findsOneWidget);
      expect(bots.chat, hasLength(1));
    },
  );

  testWidgets('replacing or resolving a selected request removes its actions', (
    tester,
  ) async {
    await mount(tester, [_worker('a')]);
    await tap(tester, 'bot_worker_approvals');
    final stale = tester.widget<FilledButton>(key('worker_approve')).onPressed!;
    publish([_worker('a', request: 'second')]);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(bridge.sessions.single.pendingPermission?.toolUseId, 'second');
    expect(sessions.state.single.pendingPermission?.toolUseId, 'second');
    expect(key('worker_approve'), findsNothing);
    stale();
    await tester.pumpAndSettle();
    expect(actions, isEmpty);
    await tap(tester, 'worker_review_a');
    server.sendText(
      jsonEncode({
        'type': 'permission_resolved',
        'sessionId': 'a',
        'toolUseId': 'second',
      }),
    );
    await tester.pump();
    await tester.pumpAndSettle();
    expect(key('worker_approve'), findsNothing);
    expect(actions, isEmpty);
  });

  test(
    'requires ownership, scope, matching conversation and current permission',
    () async {
      await connect([
        _worker('a'),
        _worker('b', owner: 'other'),
        {..._worker('c'), 'claudeSessionId': 'different'},
      ]);
      final review = bots.workerApprovals('bot').single;
      expect(review.worker.id, 'a');
      bots.show(unowned: 'a');
      expect(bots.respondToWorker(review, WorkerDecision.approve), isFalse);
      bots.show();
      bridge.markToolUseResponded('a', 'shared');
      expect(bots.workerApprovals('bot'), isEmpty);
      expect(bots.respondToWorker(review, WorkerDecision.reject), isFalse);
      expect(actions, isEmpty);
    },
  );

  test('new input under the same id, expired scope and reconnect invalidate callbacks', () async {
    await connect([_worker('a')]);
    final old = bots.workerApprovals('bot').single;
    final event = bridge.sessionList.first;
    publish([
      _worker('a', input: {'command': 'changed'}),
    ]);
    await event;
    expect(bots.respondToWorker(old, WorkerDecision.approve), isFalse);
    bridge.disconnect();
    expect(bots.respondToWorker(old, WorkerDecision.approve), isFalse);
    expect(bridge.debugQueuedMessageTypes, isNot(contains('approve')));
    await connect([_worker('a')]);
    expect(bots.respondToWorker(old, WorkerDecision.approve), isFalse);
    final current = bots.workerApprovals('bot').single;
    expect(bots.respondToWorker(current, WorkerDecision.approve), isTrue);
    expect(bots.respondToWorker(current, WorkerDecision.approve), isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(actions, hasLength(1));
  });

  test('a live decision blocks other surfaces until a new socket confirms it is still pending', () async {
    await connect([_worker('a')]);
    final old = bots.workerApprovals('bot').single;
    expect(bots.respondToWorker(old, WorkerDecision.approve), isTrue);
    bridge.send(ClientMessage.reject('shared', sessionId: 'a'));
    await Future<void>.delayed(Duration.zero);
    expect(actions, hasLength(1));
    bridge.suspendForBackground();
    expect(
      bridge.sendLiveToolResponse(
        ClientMessage.approve('shared', sessionId: 'a'),
      ),
      isFalse,
    );
    bridge.resumeFromBackground();
    await bridge.connectionStatus.firstWhere(
      (s) => s == BridgeConnectionState.connected,
    );
    final snapshot = bridge.sessionList.first;
    publish([_worker('a')]);
    await snapshot;
    bots.show();
    expect(actions, hasLength(1));
    expect(bots.respondToWorker(old, WorkerDecision.reject), isFalse);
    final retry = bots.workerApprovals('bot').single;
    expect(bots.respondToWorker(retry, WorkerDecision.reject), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(actions.map((e) => e['type']), ['approve', 'reject']);
  });

  test(
    'a confirmed worker outcome blocks a tap before the following snapshot',
    () async {
      await connect([_worker('a')]);
      final old = bots.workerApprovals('bot').single;
      final result = bridge.messages.firstWhere((m) => m is ToolResultMessage);
      server.sendText(
        jsonEncode({
          'type': 'tool_result',
          'sessionId': 'a',
          'toolUseId': 'shared',
          'content': 'Approved',
          'permissionOutcome': 'approved',
        }),
      );
      await result;
      expect(bots.respondToWorker(old, WorkerDecision.approve), isFalse);
      expect(actions, isEmpty);
    },
  );

  testWidgets(
    'a new request while typing preserves the draft and does not open the panel',
    (tester) async {
      await mount(tester, [
        {..._worker('a'), 'status': 'idle', 'pendingPermission': null},
      ]);
      expect(key('bot_worker_approvals'), findsOneWidget);
      await tester.enterText(key('bot_chat_input'), 'Keep typing');
      publish([_worker('a')]);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(key('bot_worker_approvals'), findsOneWidget);
      expect(key('worker_approve'), findsNothing);
      expect(find.text('Keep typing'), findsOneWidget);
      await tap(tester, 'bot_send');
      expect(bots.chat.single['op'], 'chat');
      expect(actions, isEmpty);
    },
  );

  testWidgets(
    'Antigravity worker shows its provider and limits approval to one request',
    (tester) async {
      await mount(tester, [
        _worker(
          'c',
          input: {
            'command': 'check',
            'availableDecisions': ['accept', 'acceptForSession', 'decline'],
          },
        ),
      ]);
      await tap(tester, 'bot_worker_approvals');
      expect(find.textContaining('Antigravity'), findsOneWidget);
      expect(key('approve_always_button'), findsNothing);
      await tap(tester, 'worker_approve');
      expect(actions.single, {
        'type': 'approve',
        'id': 'shared',
        'sessionId': 'c',
      });
    },
  );

  test('a worker moved to another project loses its actions', () async {
    await connect([_worker('a')]);
    final previous = bots.workerApprovals('bot').single;
    final snapshot = bridge.sessionList.first;
    publish([
      {
        ..._worker('a'),
        'workspace': {
          'kind': 'project',
          'projectId': 'outside',
          'rootPaths': ['/new'],
        },
      },
    ]);
    await snapshot;
    expect(bots.workerApprovals('bot'), isEmpty);
    expect(bots.respondToWorker(previous, WorkerDecision.approve), isFalse);
    expect(actions, isEmpty);
  });

  testWidgets('restricted decisions and plan text are honored', (tester) async {
    await mount(tester, [
      _worker(
        'a',
        input: {
          'command': 'check',
          'availableDecisions': ['cancel'],
        },
      ),
    ]);
    await tap(tester, 'bot_worker_approvals');
    expect(key('worker_approve'), findsNothing);
    expect(
      bots.respondToWorker(
        bots.workerApprovals('bot').single,
        WorkerDecision.approve,
      ),
      isFalse,
    );
    await tap(tester, 'worker_reject');
    publish([
      _worker(
        'a',
        tool: 'ExitPlanMode',
        request: 'plan',
        input: {'plan': 'Review changes'},
      ),
    ]);
    await tester.pump();
    await tester.pumpAndSettle();
    await tap(tester, 'bot_worker_approvals');
    expect(find.text('Review changes'), findsOneWidget);
    await tap(tester, 'worker_approve');
    expect(actions.last, {'type': 'approve', 'id': 'plan', 'sessionId': 'a'});
  });

  testWidgets('question options send an answer to the selected session only', (
    tester,
  ) async {
    await mount(tester, [
      _worker(
        'a',
        tool: 'AskUserQuestion',
        input: {
          'questions': [
            {
              'id': 'q',
              'question': 'Which?',
              'options': [
                {'label': 'Blue'},
                {'label': 'Green'},
              ],
            },
          ],
        },
      ),
    ]);
    bots.show(operations: [_operation('reply', 'b', 'thread-b')]);
    await tester.pumpAndSettle();
    await tap(tester, 'bot_worker_approvals');
    expect(key('worker_approve'), findsNothing);
    await tester.enterText(key('ask_custom_text_input'), 'Unsent answer');
    await tester.pumpAndSettle();
    await tap(tester, 'bot_pending_reply');
    expect(find.text('Unsent answer'), findsOneWidget);
    expect(key('bot_latest'), findsOneWidget);
    expect(actions, isEmpty);
    await tester.ensureVisible(find.text('Green'));
    await tester.tap(find.text('Green'));
    await tester.pumpAndSettle();
    expect(actions.single, {
      'type': 'answer',
      'toolUseId': 'shared',
      'sessionId': 'a',
      'result': 'Green',
    });
  });
}
