import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/background_tasks_bar.dart';
import 'package:ccpocket/features/session_transcript/session_transcript_screen.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_cubit.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_state.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/subagent_ref.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/assistant_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_screen/helpers/chat_test_helpers.dart';

class _Bridge extends MockBridgeService {
  _Bridge({this.supported = true});

  final bool supported;
  final sent = <Map<String, dynamic>>[];

  @override
  bool get supportsSubagentTranscript => supported;

  @override
  void send(ClientMessage message) {
    final json = jsonDecode(message.toJson()) as Map<String, dynamic>;
    if (json['type'] == 'get_subagent_transcript') {
      sent.add(json);
    } else {
      super.send(message);
    }
  }
}

SessionTranscriptMessage _page(
  Map<String, dynamic> request, {
  required List<String> texts,
  int start = 0,
}) => SessionTranscriptMessage(
  sessionId: request['sessionId'] as String,
  requestId: request['requestId'] as String,
  provider: 'claude',
  startIndex: start,
  endIndex: start + texts.length,
  total: start + texts.length,
  messages: [
    for (final text in texts)
      PastMessage(
        role: 'assistant',
        content: [TextContent(text: text)],
      ),
  ],
);

ErrorMessage _notFound(Map<String, dynamic> request) => ErrorMessage(
  message: 'Sub-agent not found',
  errorCode: 'subagent_not_found',
  sessionId: request['sessionId'] as String,
  requestId: request['requestId'] as String,
);

void main() {
  group('SubagentRef', () {
    (String?, String?, String?)? ref(String name, Map<String, dynamic> input) {
      final ref = SubagentRef.fromToolUse(
        toolUseId: 't1',
        name: name,
        input: input,
      );
      return ref == null ? null : (ref.agentId, ref.toolUseId, ref.title);
    }

    test('comes from the tool call that starts a sub-agent', () {
      expect(ref('Agent', {'description': 'Look'}), (null, 't1', 'Look'));
      expect(ref('Task', {}), (null, 't1', null));
      expect(
        ref('SubAgent', {
          'receiverThreadIds': ['c1'],
          'agentPath': '/root/tests',
        }),
        ('c1', null, 'tests'),
      );
      expect(
        ref('SubAgent', {
          'receiverThreadIds': ['c1', 'c2'],
        }),
        isNull,
      );
      expect(ref('SubAgent', {'tool': 'wait'}), isNull);
      // Its text is on the card only.
      expect(
        ref('SubAgent', {
          'tool': 'sendInput',
          'prompt': 'Also check the docs',
          'receiverThreadIds': ['c1'],
        }),
        isNull,
      );
      expect(ref('Bash', {'command': 'ls'}), isNull);
    });

    test('comes from the background tasks that are sub-agents', () {
      SubagentRef? of(String type) => SubagentRef.fromTask(
        BackgroundTaskInfo(taskId: 'a1', taskType: type, description: 'Look'),
      );
      expect(of('local_agent')?.agentId, 'a1');
      expect(of('codex_agent')?.title, 'Look');
      expect(of('local_bash'), isNull);
      expect(of('antigravity_agent'), isNull);
    });
  });

  group('SessionTranscriptCubit', () {
    late StreamController<ServerMessage> messages;
    late List<Map<String, dynamic>> sent;
    late bool working;

    SessionTranscriptCubit create([
      SubagentRef subagent = const SubagentRef.toolUse('t1'),
    ]) => SessionTranscriptCubit(
      messages: messages.stream,
      send: (message) =>
          sent.add(jsonDecode(message.toJson()) as Map<String, dynamic>),
      sessionId: 's1',
      untilLatestCompaction: false,
      subagent: subagent,
      isWorking: () => working,
      pageSize: 2,
      refreshInterval: const Duration(seconds: 3),
    );

    List<String> texts(SessionTranscriptCubit cubit) => [
      for (final entry in cubit.state.entries)
        if (entry case ServerChatEntry(message: final AssistantServerMessage m))
          (m.message.content.first as TextContent).text,
    ];

    setUp(() {
      messages = StreamController<ServerMessage>.broadcast(sync: true);
      sent = [];
      working = true;
    });
    tearDown(() => messages.close());

    testWidgets('follows the sub-agent, and stops soon after its work', (
      tester,
    ) async {
      final cubit = create()..load();
      expect(sent.single, {
        'type': 'get_subagent_transcript',
        'sessionId': 's1',
        'requestId': isA<String>(),
        'toolUseId': 't1',
        'limit': 2,
      });
      messages.add(_page(sent.last, texts: ['c', 'd'], start: 2));
      expect(texts(cubit), ['c', 'd']);

      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(2));
      expect(sent.last['limit'], 4);
      // An answer that takes its time is not asked for twice.
      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(2));
      // Rows above those already shown stay behind "Load older messages".
      messages.add(_page(sent.last, texts: ['b', 'c', 'd', 'e'], start: 1));
      expect(texts(cubit), ['c', 'd', 'e']);
      expect(cubit.state.startIndex, 2);

      working = false;
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(seconds: 3));
        messages.add(_page(sent.last, texts: ['c', 'd', 'e', 'f'], start: 2));
      }
      expect(sent, hasLength(4));
      expect(texts(cubit), ['c', 'd', 'e', 'f']);
      await cubit.close();
    });

    testWidgets('puts the task of a Codex sub-agent at the very start', (
      tester,
    ) async {
      final cubit = create(
        SubagentRef.fromToolUse(
          toolUseId: 't1',
          name: 'SubAgent',
          input: const {
            'tool': 'spawnAgent',
            'prompt': 'Check the tests',
            'receiverThreadIds': ['c1'],
          },
        )!,
      )..load();
      List<String> tasks() => [
        for (final entry in cubit.state.entries)
          if (entry is UserChatEntry) entry.text,
      ];
      messages.add(_page(sent.last, texts: ['b', 'c'], start: 1));
      expect(tasks(), isEmpty);
      cubit.loadOlder();
      messages.add(_page(sent.last, texts: ['a', 'b']));
      expect(tasks(), ['Check the tests']);
      expect(cubit.state.entries.first, isA<UserChatEntry>());
      await tester.pump(const Duration(seconds: 3));
      messages.add(_page(sent.last, texts: ['a', 'b', 'c', 'd']));
      expect(tasks(), ['Check the tests']);
      expect(texts(cubit), ['a', 'b', 'c', 'd']);
      await cubit.close();
    });

    testWidgets('leaves the rows alone while older ones are read', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['a']));
      cubit.holdRefresh = true;
      await tester.pump(const Duration(seconds: 30));
      expect(sent, hasLength(1));
      cubit.holdRefresh = false;
      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(2));
      await cubit.close();
    });

    testWidgets('drops a refresh that arrives after scrolling up', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['a']));
      working = false;
      await tester.pump(const Duration(seconds: 3));
      messages.add(_page(sent.last, texts: ['a']));
      // The last refresh after the work.
      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(3));
      cubit.holdRefresh = true;
      messages.add(_page(sent.last, texts: ['a', 'b']));
      expect(texts(cubit), ['a']);
      await tester.pump(const Duration(seconds: 9));
      expect(sent, hasLength(3));
      // Back at the end, the reader still gets the last rows.
      cubit.holdRefresh = false;
      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(4));
      messages.add(_page(sent.last, texts: ['a', 'b']));
      expect(texts(cubit), ['a', 'b']);
      await cubit.close();
    });

    testWidgets('shows a refresh the reader asked for while scrolled up', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['a']));
      cubit
        ..holdRefresh = true
        ..refresh();
      messages.add(_page(sent.last, texts: ['a', 'b']));
      expect(texts(cubit), ['a', 'b']);
      // Also when one by the timer is on its way already.
      cubit.holdRefresh = false;
      await tester.pump(const Duration(seconds: 3));
      expect(sent, hasLength(3));
      cubit
        ..holdRefresh = true
        ..refresh();
      expect(sent, hasLength(3));
      messages.add(_page(sent.last, texts: ['a', 'b', 'c']));
      expect(texts(cubit), ['a', 'b', 'c']);
      await cubit.close();
    });

    testWidgets('loads older rows even while a refresh is on its way', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['c', 'd'], start: 2));
      await tester.pump(const Duration(seconds: 3));
      final refresh = sent.last;
      cubit.loadOlder();
      expect(sent.last['beforeIndex'], 3);
      messages.add(_page(refresh, texts: ['c', 'd', 'e'], start: 2));
      expect(texts(cubit), ['c', 'd']);
      messages.add(_page(sent.last, texts: ['b', 'c'], start: 1));
      expect(texts(cubit), ['b', 'c', 'd']);
      // The next refresh covers them all.
      await tester.pump(const Duration(seconds: 3));
      expect(sent.last['limit'], 5);
      messages.add(_page(sent.last, texts: ['a', 'b', 'c', 'd', 'e']));
      expect(texts(cubit), ['b', 'c', 'd', 'e']);
      await cubit.close();
    });

    testWidgets('puts rows that no longer fit back behind the button', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['a', 'b', 'c']));
      await tester.pump(const Duration(seconds: 3));
      messages.add(_page(sent.last, texts: ['c', 'd'], start: 2));
      expect(texts(cubit), ['c', 'd']);
      expect(cubit.state.hasOlder, isTrue);
      await cubit.close();
    });

    testWidgets('shows a change in a row, and only then builds anew', (
      tester,
    ) async {
      final cubit = create()..load();
      SessionTranscriptMessage run(String output) => SessionTranscriptMessage(
        sessionId: 's1',
        requestId: sent.last['requestId'] as String,
        provider: 'codex',
        startIndex: 0,
        endIndex: 3,
        total: 3,
        messages: [
          PastMessage.fromJson({
            'role': 'assistant',
            'content': [
              {
                'type': 'tool_use',
                'id': 'c1',
                'name': 'Bash',
                'input': {'command': 'ls'},
              },
            ],
          }),
          PastMessage.fromJson({
            'role': 'tool_result',
            'toolUseId': 'c1',
            'content': output,
          }),
          PastMessage.fromJson({'role': 'assistant', 'content': 'Working'}),
        ],
      );
      messages.add(run('a.js'));
      final first = cubit.state;
      await tester.pump(const Duration(seconds: 3));
      messages.add(run('a.js'));
      expect(identical(cubit.state, first), isTrue);
      await tester.pump(const Duration(seconds: 3));
      messages.add(run('a.js b.js'));
      expect(
        [
          for (final entry in cubit.state.entries)
            if (entry case ServerChatEntry(
              message: ToolResultMessage(:final content),
            ))
              content,
        ],
        ['a.js b.js'],
      );
      await cubit.close();
    });

    testWidgets('keeps what is shown when a refresh fails', (tester) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['a']));
      await tester.pump(const Duration(seconds: 3));
      messages.add(
        ErrorMessage(
          message: 'Busy',
          errorCode: 'session_transcript_failed',
          sessionId: 's1',
          requestId: sent.last['requestId'] as String,
        ),
      );
      expect(cubit.state.status, SessionTranscriptStatus.loaded);
      expect(texts(cubit), ['a']);
      await cubit.close();
    });

    testWidgets('drops rows that turn out to be of another sub-agent', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_page(sent.last, texts: ['x', 'y'], start: 2));
      await tester.pump(const Duration(seconds: 3));
      // The reader scrolls up before the answer arrives.
      cubit.holdRefresh = true;
      messages.add(_notFound(sent.last));
      expect(cubit.state.status, SessionTranscriptStatus.subagentNotFound);
      expect(cubit.state.entries, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      expect(sent.last['limit'], 2);
      messages.add(_page(sent.last, texts: ['a']));
      expect(texts(cubit), ['a']);
      expect(cubit.state.hasOlder, isFalse);
      await cubit.close();
    });

    testWidgets('waits for a sub-agent the Bridge does not know yet', (
      tester,
    ) async {
      final cubit = create()..load();
      messages.add(_notFound(sent.last));
      expect(cubit.state.status, SessionTranscriptStatus.subagentNotFound);
      await tester.pump(const Duration(seconds: 3));
      messages.add(_page(sent.last, texts: ['a']));
      expect(cubit.state.status, SessionTranscriptStatus.loaded);
      expect(texts(cubit), ['a']);
      await cubit.close();
    });
  });

  test('its reads are not queued for replay while offline', () {
    SharedPreferences.setMockInitialValues({});
    final offline = BridgeService();
    addTearDown(offline.dispose);
    offline
      ..send(
        ClientMessage.getSubagentTranscript(
          sessionId: 's1',
          requestId: 'r1',
          toolUseId: 't1',
        ),
      )
      ..send(ClientMessage.listWorktrees('/p'));
    expect(offline.debugQueuedMessageTypes, ['list_worktrees']);
  });

  group('opening', () {
    late StreamingStateCubit streaming;

    Future<(_Bridge, ChatSessionCubit)> pump(
      WidgetTester tester,
      Widget child, {
      bool supported = true,
      Provider provider = Provider.claude,
    }) async {
      final bridge = _Bridge(supported: supported);
      streaming = StreamingStateCubit();
      final cubit = ChatSessionCubit(
        sessionId: 's1',
        provider: provider,
        bridge: bridge,
        streamingCubit: streaming,
      );
      addTearDown(() async {
        await cubit.close();
        await streaming.close();
        bridge.dispose();
      });
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: AppTheme.darkTheme,
            home: BlocProvider.value(
              value: cubit,
              child: Scaffold(body: child),
            ),
          ),
        ),
      );
      return (bridge, cubit);
    }

    const tile = ToolUseTile(
      toolUseId: 't1',
      name: 'Agent',
      input: {'description': 'Check the docs', 'prompt': 'Read them all'},
    );

    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('a tap on its card shows the conversation', (tester) async {
      final (bridge, _) = await pump(tester, tile);
      await tester.tap(find.byType(ToolUseTile));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SessionTranscriptScreen), findsOneWidget);
      expect(find.text('Check the docs'), findsOneWidget);
      expect(bridge.sent.first['toolUseId'], 't1');
      bridge.emitMessage(_notFound(bridge.sent.first));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining("isn't available yet"), findsOneWidget);
      // The card does not unfold any more, so the task is shown here.
      expect(find.text('Read them all'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('subagent_refresh_button')));
      expect(bridge.sent, hasLength(2));
      bridge.emitMessage(_page(bridge.sent.last, texts: ['Docs are fine']));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        find.textContaining('Docs are fine', findRichText: true),
        findsWidgets,
      );
      await leave(tester);
    });

    testWidgets('a sub-agent another one started opens from there', (
      tester,
    ) async {
      final (bridge, _) = await pump(tester, tile);
      await tester.tap(find.byType(ToolUseTile));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final request = bridge.sent.single;
      bridge.emitMessage(
        SessionTranscriptMessage(
          sessionId: 's1',
          requestId: request['requestId'] as String,
          provider: 'claude',
          startIndex: 0,
          endIndex: 1,
          total: 1,
          messages: const [
            PastMessage(
              role: 'assistant',
              content: [
                ToolUseContent(
                  id: 't2',
                  name: 'Agent',
                  input: {'description': 'Check the links'},
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.byType(ToolUseTile));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Check the links'), findsOneWidget);
      expect(bridge.sent.last['toolUseId'], 't2');
      await leave(tester);
    });

    testWidgets('a tap unfolds the card with an older Bridge', (tester) async {
      final (bridge, _) = await pump(tester, tile, supported: false);
      await tester.tap(find.byType(ToolUseTile));
      await tester.pump();
      expect(find.byType(SessionTranscriptScreen), findsNothing);
      expect(find.byKey(const ValueKey('tool_use_card_header')), findsOne);
      expect(bridge.sent, isEmpty);
      await leave(tester);
    });

    testWidgets('a tap in the list of running tasks shows it', (tester) async {
      final (bridge, cubit) = await pump(
        tester,
        const SessionBackgroundTasksBar(),
      );
      bridge.emitMessage(
        const BackgroundTasksMessage(
          sessionId: 's1',
          tasks: [
            BackgroundTaskInfo(
              taskId: 'a1',
              taskType: 'local_agent',
              description: 'Check the docs',
            ),
            BackgroundTaskInfo(
              taskId: 'b1',
              taskType: 'local_bash',
              description: 'Wait for CI',
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(cubit.state.backgroundTasks, hasLength(2));
      await tester.tap(find.byKey(const ValueKey('background_tasks_bar')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('background_task_a1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SessionTranscriptScreen), findsOneWidget);
      expect(find.byType(BackgroundTasksSheet), findsNothing);
      expect(bridge.sent.first['agentId'], 'a1');
      await leave(tester);
    });

    testWidgets('it stays open when the last task ends as the list closes', (
      tester,
    ) async {
      final (bridge, _) = await pump(tester, const SessionBackgroundTasksBar());
      bridge.emitMessage(
        const BackgroundTasksMessage(
          sessionId: 's1',
          tasks: [BackgroundTaskInfo(taskId: 'a1', taskType: 'local_agent')],
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('background_tasks_bar')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('background_task_a1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(BackgroundTasksSheet), findsOneWidget);
      bridge.emitMessage(
        const BackgroundTasksMessage(sessionId: 's1', tasks: []),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SessionTranscriptScreen), findsOneWidget);
      await leave(tester);
    });
  });
}
