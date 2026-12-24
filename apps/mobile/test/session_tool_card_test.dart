import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/features/bots/state/bot_cubit.dart';
import 'package:ccpocket/features/chat_session/lite_mode_projection.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/chat_display_filter.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/theme/provider_style.dart';
import 'package:ccpocket/utils/session_tools.dart';
import 'package:ccpocket/widgets/bubbles/assistant_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Bots extends BotCubit {
  _Bots(BridgeService bridge, SharedPreferences prefs)
    : super(bridge, prefs, () => const {});

  void setName(String name) => emit(
    state.copyWith(
      loaded: true,
      supported: true,
      display: BotDisplay.stories,
      bots: [
        BotProfile({
          'id': 'bot-123',
          'name': name,
          'version': 1,
          'provider': 'codex',
        }),
      ],
    ),
  );
}

Widget _wrap(
  Widget child, {
  List<SessionInfo> sessions = const [],
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    home: BlocProvider<ActiveSessionsCubit>(
      create: (_) => ActiveSessionsCubit(sessions, const Stream.empty()),
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

SessionInfo _session(String id, {String? name, String provider = 'codex'}) {
  return SessionInfo.fromJson({
    'id': id,
    'provider': provider,
    'projectPath': '/work/app',
    'status': 'idle',
    'createdAt': '2026-12-01T00:00:00.000Z',
    'lastActivityAt': '2026-12-01T00:00:00.000Z',
    'gitBranch': 'main',
    'lastMessage': '',
    'name': ?name,
  });
}

ServerChatEntry _toolUse(String id, String name, Map<String, dynamic> input) {
  return ServerChatEntry(
    AssistantServerMessage(
      message: AssistantMessage(
        id: 'a-$id',
        role: 'assistant',
        content: [ToolUseContent(id: id, name: name, input: input)],
        model: 'm',
      ),
    ),
  );
}

void main() {
  testWidgets(
    'updates a reply when the Bot list arrives without changing its target',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final bridge = BridgeService();
      final bots = _Bots(bridge, await SharedPreferences.getInstance());
      addTearDown(bridge.dispose);
      addTearDown(bots.close);
      const input = {'to': 'bot-123', 'message': 'done', 'expect_reply': false};
      await tester.pumpWidget(
        BlocProvider<BotCubit>.value(
          value: bots,
          child: _wrap(
            const ToolUseTile(name: sessionSendToolName, input: input),
            locale: const Locale('ja'),
            sessions: [_session('worker', name: 'Sozoro PdM')],
          ),
        ),
      );
      expect(find.text('bot-123へ送信'), findsOneWidget);
      bots.setName('Sozoro PdM');
      await tester.pumpAndSettle();
      expect(find.text('Sozoro PdMへ送信'), findsOneWidget);
      expect(find.text('返信不要'), findsOneWidget);
      expect(
        tester
            .widget<InkWell>(
              find.byKey(const ValueKey('session_send_recipient')),
            )
            .onTap,
        isNull,
      );
      bots.setName('  ');
      await tester.pumpAndSettle();
      expect(find.text('bot-123へ送信'), findsOneWidget);
    },
  );

  testWidgets('shows a sent message with its recipient, not as a raw tool', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const ToolUseTile(
          name: sessionSendToolName,
          input: {'to': 'aa11', 'message': 'Scene 1 is ready'},
        ),
        sessions: [_session('aa11', name: 'Render')],
      ),
    );
    // The id the agent used is shown as the session's name.
    expect(find.text('Sent to Render'), findsOneWidget);
    expect(find.text('Scene 1 is ready'), findsOneWidget);
    expect(find.textContaining('mcp__sozoro'), findsNothing);
    expect(find.textContaining('mcp__ccpocket'), findsNothing);
    expect(find.text('No reply needed'), findsNothing);
  });

  testWidgets('marks a notice', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const ToolUseTile(
          name: sessionSendToolName,
          input: {
            'to': 'Render',
            'message': 'GPU is up',
            'expect_reply': false,
          },
        ),
      ),
    );
    expect(find.text('Sent to Render'), findsOneWidget);
    expect(find.text('No reply needed'), findsOneWidget);
  });

  testWidgets('keeps the name the agent wrote when the session is gone', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const ToolUseTile(
          name: sessionSendToolName,
          input: {'to': '@Old helper', 'message': 'hi'},
        ),
      ),
    );
    expect(find.text('Sent to Old helper'), findsOneWidget);
  });

  testWidgets('shows a look at the other sessions as one line', (tester) async {
    await tester.pumpWidget(
      _wrap(const ToolUseTile(name: sessionListToolName, input: {})),
    );
    expect(find.text('Checked the other sessions'), findsOneWidget);
  });

  testWidgets('shows a read of another session as one line', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const ToolUseTile(
          name: sessionReadToolName,
          input: {'session': '@Old helper'},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('session_read_tool')), findsOneWidget);
    expect(find.text('Read the latest messages of Old helper'), findsOneWidget);
  });

  test('hides what was read from another session, not a failed read', () {
    expect(
      isRoutineSessionToolResult(
        sessionReadToolName,
        'The latest 2 message(s) of "Render" (id b; codex, working) …',
      ),
      isTrue,
    );
    expect(
      isRoutineSessionToolResult(
        sessionReadToolName,
        '"Render" (id b; codex, idle) has no messages yet.',
      ),
      isTrue,
    );
    expect(
      isRoutineSessionToolResult(
        sessionReadToolName,
        'No session "x" in this project.',
      ),
      isFalse,
    );
  });

  testWidgets('shows a postponed reply as one line', (tester) async {
    await tester.pumpWidget(
      _wrap(const ToolUseTile(name: sessionReplyLaterToolName, input: {})),
    );
    expect(find.text('Postponed the reply'), findsOneWidget);
    expect(
      isRoutineSessionToolResult(
        sessionReplyLaterToolName,
        'Your reply to "Planner" is postponed: nothing goes back …',
      ),
      isTrue,
    );
    expect(
      isRoutineSessionToolResult(
        sessionReplyLaterToolName,
        'No message from another session is waiting for your reply …',
      ),
      isFalse,
    );
  });

  testWidgets('shows worker tools with the task and the agent', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const Column(
          children: [
            ToolUseTile(
              name: sessionStartWorkerToolName,
              input: {
                'provider': 'antigravity',
                'name': 'API tests',
                'prompt': 'Fix the tests',
              },
            ),
            ToolUseTile(
              name: sessionStartWorkerToolName,
              input: {'provider': 'codex', 'prompt': 'Look around'},
            ),
            ToolUseTile(
              name: sessionStopWorkerToolName,
              input: {'session': 'w1'},
            ),
            ToolUseTile(name: sessionWorkerCompleteToolName, input: {}),
          ],
        ),
        sessions: [_session('w1', name: 'API tests')],
      ),
    );
    final started = tester.widget<Text>(find.text('Started API tests'));
    expect(started.style?.color, antigravityAccentDark);
    expect(find.text('Fix the tests'), findsOneWidget);
    expect(find.text('Started a worker'), findsOneWidget);
    expect(find.text('Stopped API tests'), findsOneWidget);
    expect(find.text('Marked the assignment complete'), findsOneWidget);
    expect(find.byIcon(Icons.chevron_right), findsNWidgets(2));
    // An unnamed worker that no result names cannot be found any more.
    await tester.tap(find.text('Started a worker'));
    await tester.pump();
    expect(find.text('This worker is not running'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));

    for (final (tool, done, refused) in const [
      (
        sessionStartWorkerToolName,
        'Started the worker "API tests" (id w1; codex). It is working …',
        'No worker was started. The limit is reached.',
      ),
      (
        sessionStopWorkerToolName,
        'Stopped the worker "API tests" (id w1). …',
        '"x" is no running worker that this session started.',
      ),
      (
        sessionWorkerCompleteToolName,
        'Marked complete. Send your final answer now.',
        'No eligible assignment. Leave the session open.',
      ),
    ]) {
      expect(isRoutineSessionToolResult(tool, done), isTrue);
      expect(isRoutineSessionToolResult(tool, refused), isFalse);
    }
  });

  test('hides only the results that repeat the card', () {
    expect(
      isRoutineSessionToolResult(
        sessionSendToolName,
        'Delivered to "Render"; it is reading it now.',
      ),
      isTrue,
    );
    expect(
      isRoutineSessionToolResult(sessionSendToolName, 'Queued for "Render"'),
      isTrue,
    );
    expect(isRoutineSessionToolResult(sessionSendToolName, ''), isTrue);
    expect(
      isRoutineSessionToolResult(sessionSendToolName, 'Held for "Render": …'),
      isFalse,
    );
    expect(
      isRoutineSessionToolResult(sessionSendToolName, 'No session "x"'),
      isFalse,
    );
    expect(
      isRoutineSessionToolResult(
        sessionListToolName,
        '1 other session(s) in this project: …',
      ),
      isTrue,
    );
    expect(isRoutineSessionToolResult('Bash', 'Delivered to x'), isFalse);
  });

  test('counts session tools as agent conversation in the display filter', () {
    final entries = <ChatEntry>[
      _toolUse('s1', sessionSendToolName, {'to': 'Render', 'message': 'x'}),
      _toolUse('s2', sessionListToolName, {}),
      _toolUse('o1', 'mcp__dart__analyze', {}),
    ];
    List<String> names(ChatDisplayFilter filter) => [
      for (final entry in liteModeEntries(entries, filter: filter))
        if (entry case ServerChatEntry(
          message: AssistantServerMessage(:final message),
        ))
          for (final part in message.content)
            if (part is ToolUseContent) part.name,
    ];
    // The recommended preset hides other tools but keeps these.
    expect(names(ChatDisplayFilter.recommended), [
      sessionSendToolName,
      sessionListToolName,
    ]);
    expect(names(ChatDisplayFilter.all.copyWith(subagents: false)), [
      'mcp__dart__analyze',
    ]);
  });

  testWidgets(
    'renders both sozoro and legacy ccpocket session tool names identically in cards and lite mode',
    (tester) async {
      for (final prefix in ['mcp__sozoro__', 'mcp__ccpocket__']) {
        final send = '${prefix}send_message';
        final list = '${prefix}list_sessions';
        final read = '${prefix}read_session';
        final later = '${prefix}reply_later';
        final question = '${prefix}ask_user_async';

        await tester.pumpWidget(
          _wrap(
            Column(
              children: [
                ToolUseTile(
                  name: send,
                  input: const {'to': 'aa11', 'message': 'Scene 1 is ready'},
                ),
                ToolUseTile(name: list, input: const {}),
                ToolUseTile(name: read, input: const {'session': 'aa11'}),
                ToolUseTile(name: later, input: const {}),
              ],
            ),
            sessions: [_session('aa11', name: 'Render')],
          ),
        );

        expect(find.text('Sent to Render'), findsOneWidget);
        expect(find.text('Checked the other sessions'), findsOneWidget);
        expect(find.text('Read the latest messages of Render'), findsOneWidget);
        expect(find.text('Postponed the reply'), findsOneWidget);
        expect(find.textContaining(prefix), findsNothing);

        expect(
          isRoutineSessionToolResult(send, 'Delivered to "Render"; reading.'),
          isTrue,
        );
        expect(isRoutineSessionToolResult(list, '1 other session'), isTrue);
        expect(
          isRoutineSessionToolResult(read, 'The latest 1 message(s) of "R"'),
          isTrue,
        );
        expect(
          isRoutineSessionToolResult(later, 'Your reply to "R" is postponed'),
          isTrue,
        );
        expect(
          isRoutineSessionToolResult(question, 'Question posted. Continue.'),
          isTrue,
        );

        final entries = <ChatEntry>[
          _toolUse('s1', send, {'to': 'Render', 'message': 'x'}),
          _toolUse('s2', list, {}),
          _toolUse('q1', question, {'question': 'Where?'}),
          _toolUse('o1', 'mcp__dart__analyze', {}),
        ];
        final keptNames = [
          for (final entry in liteModeEntries(
            entries,
            filter: ChatDisplayFilter.recommended,
          ))
            if (entry case ServerChatEntry(
              message: AssistantServerMessage(:final message),
            ))
              for (final part in message.content)
                if (part is ToolUseContent) part.name,
        ];
        expect(keptNames, [send, list, question]);
      }
    },
  );
}
