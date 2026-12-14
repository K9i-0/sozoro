import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/async_question_answers.dart';
import 'package:ccpocket/features/chat_session/lite_mode_projection.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_state.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/session_transcript/state/session_transcript_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_spacing.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/ask_question_option_button.dart';
import 'package:ccpocket/widgets/bubbles/question_answer_transcript_bubble.dart';
import 'package:ccpocket/widgets/bubbles/thinking_bubble.dart';
import 'package:ccpocket/widgets/message_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart' show BlocProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_session_cubit_test.dart' show MockBridgeService;

void expectAnswer(WidgetTester tester, String label) {
  final card = find.byType(QuestionAnswerTranscriptBubble);
  expect(card, findsOneWidget);
  expect(find.byType(AskUserQuestionWidget), findsNothing);
  expect(find.text('Answered'), findsOneWidget);
  final options = tester.widgetList<AskQuestionOptionButton>(
    find.descendant(of: card, matching: find.byType(AskQuestionOptionButton)),
  );
  expect(options.where((o) => o.isSelected).map((o) => o.label), [label]);
  expect(options.every((o) => o.onTap == null), isTrue);
  expect(
    tester.getTopLeft(find.text(label)).dx,
    greaterThan(AppSpacing.bubbleMarginH),
  );
}

void main() {
  for (final provider in [Provider.claude, Provider.antigravity]) {
    for (final toolName in [
      'mcp__sozoro__ask_user_async',
      'mcp__ccpocket__ask_user_async',
    ]) {
      testWidgets(
        'keeps $provider MCP questions ($toolName) in filtered chat while working',
        (tester) async {
          final bridge = MockBridgeService()
            ..inputDelivery = true
            ..antigravityQueues = true;
          final streaming = StreamingStateCubit();
          final cubit = ChatSessionCubit(
            sessionId: 's',
            provider: provider,
            bridge: bridge,
            streamingCubit: streaming,
          );
          addTearDown(() async {
            await cubit.close();
            await streaming.close();
            bridge.dispose();
          });
          final msg = AssistantServerMessage(
            message: AssistantMessage(
              id: 'm',
              role: 'assistant',
              model: 'test',
              content: [
                ToolUseContent(
                  id: 'tool-1',
                  name: toolName,
                  input: const {'question': 'Where?', 'options': 'Here\nThere'},
                ),
              ],
            ),
          );
          bridge.emitMessage(
            const StatusMessage(status: ProcessStatus.running),
          );
          bridge.emitMessage(msg);
          expect(liteModeEntries([ServerChatEntry(msg)]), hasLength(1));
          await tester.pumpWidget(
            MaterialApp(
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.darkTheme,
              home: Scaffold(
                body: BlocProvider.value(
                  value: cubit,
                  child: SingleChildScrollView(
                    child: ServerMessageWidget(message: msg),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(cubit.state.approval, const ApprovalState.none());
          expect(find.text('Where?'), findsOneWidget);
          await tester.tap(find.text('There'));
          await tester.pump();
          final input = bridge.sentMessages
              .map((m) => jsonDecode(m.toJson()))
              .singleWhere((m) => m['type'] == 'input');
          expect(input['text'], '> Where?\n\nThere');
          expect(input['delivery'], 'steer');
          await tester.pump();
          expectAnswer(tester, 'There');
        },
      );
    }
  }

  testWidgets('keeps optional RPC questions inline and answers via RPC', (
    tester,
  ) async {
    final bridge = MockBridgeService();
    final streaming = StreamingStateCubit();
    final cubit = ChatSessionCubit(
      sessionId: 's',
      provider: Provider.codex,
      bridge: bridge,
      streamingCubit: streaming,
    );
    addTearDown(() async {
      await cubit.close();
      await streaming.close();
      bridge.dispose();
    });
    const request = PermissionRequestMessage(
      toolUseId: 'rpc',
      toolName: 'AskUserQuestion',
      input: {
        'isBlocking': false,
        'questions': [
          {
            'id': 'q',
            'question': 'Which?',
            'options': [
              {'label': 'Yes'},
            ],
          },
        ],
      },
    );
    bridge.emitMessage(request);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: BlocProvider.value(
            value: cubit,
            child: const SingleChildScrollView(
              child: ServerMessageWidget(message: request, isCodex: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(cubit.state.inlineQuestionId, 'rpc');
    await tester.tap(find.text('Yes'));
    await tester.pump();
    expect(jsonDecode(bridge.sentMessages.last.toJson())['type'], 'answer');
    expect(cubit.state.inlineQuestionId, isNull);
  });

  for (final status in [ProcessStatus.running, ProcessStatus.idle]) {
    testWidgets('answers inline during $status without an approval', (
      tester,
    ) async {
      final bridge = MockBridgeService()..inputDelivery = true;
      final streaming = StreamingStateCubit();
      final cubit = ChatSessionCubit(
        sessionId: 's',
        provider: Provider.codex,
        bridge: bridge,
        streamingCubit: streaming,
      );
      addTearDown(() async {
        await cubit.close();
        await streaming.close();
        bridge.dispose();
      });
      bridge.emitMessage(StatusMessage(status: status));
      final msg = AssistantServerMessage(
        message: AssistantMessage.fromJson({
          'id': 'call-1',
          'content': [
            if (status == ProcessStatus.running)
              {'type': 'thinking', 'thinking': 'Considering routes'},
            {
              'type': 'text',
              'text': 'Which?\n- A\n- B',
              'asyncInput': {
                'intro': '',
                'questions': [
                  {
                    'id': '0',
                    'question': 'Which?',
                    'options': [
                      {'label': 'A'},
                      {'label': 'B'},
                    ],
                  },
                ],
              },
            },
          ],
        }),
      );
      bridge.emitMessage(msg);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: BlocProvider.value(
              value: cubit,
              child: SingleChildScrollView(
                child: ServerMessageWidget(message: msg, isCodex: true),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(cubit.state.approval, const ApprovalState.none());
      expect(
        find.byType(ThinkingBubble),
        status == ProcessStatus.running ? findsOneWidget : findsNothing,
      );
      expect(find.text('Which?'), findsOneWidget);
      expect(find.text('Which?\n- A\n- B'), findsNothing);
      await tester.tap(find.text('B'));
      await tester.pump();
      final input = bridge.sentMessages
          .map((m) => jsonDecode(m.toJson()))
          .singleWhere((m) => m['type'] == 'input');
      expect(input['text'], '> Which?\n\nB');
      expect(input['delivery'], 'steer');
      await tester.pump();
      expectAnswer(tester, 'B');
      // A rejection can arrive before the delayed pending panel is visible.
      bridge.emitMessage(
        InputRejectedMessage(
          sessionId: 's',
          clientMessageId: input['clientMessageId'],
          reason: 'Queue is full',
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(AskUserQuestionWidget), findsOneWidget);
      expect(
        cubit.state.entries.whereType<UserChatEntry>().single.status,
        MessageStatus.failed,
      );
      await tester.tap(find.text('A'));
      await tester.pump();
      await tester.pump();
      final retry = jsonDecode(bridge.sentMessages.last.toJson());
      expect(retry['text'], '> Which?\n\nA');
      expectAnswer(tester, 'A');
      bridge.emitMessage(
        UserInputMessage(
          text: retry['text'],
          clientMessageId: retry['clientMessageId'],
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expectAnswer(tester, 'A');
      expect(cubit.state.queuedInput, isNull);
      expect(find.text('Which?\n- A\n- B'), findsNothing);
    });
  }

  testWidgets('only the newest unanswered copy accepts an answer', (
    tester,
  ) async {
    final bridge = MockBridgeService();
    final streaming = StreamingStateCubit();
    final cubit = ChatSessionCubit(
      sessionId: 's',
      provider: Provider.codex,
      bridge: bridge,
      streamingCubit: streaming,
    );
    addTearDown(() async {
      await cubit.close();
      await streaming.close();
      bridge.dispose();
    });
    const content = [
      TextContent(
        text: 'Where?',
        asyncInput: {
          'questions': [
            {
              'id': '0',
              'question': 'Where?',
              'options': [
                {'label': 'Here'},
                {'label': 'There'},
              ],
            },
          ],
        },
      ),
    ];
    final messages = [
      for (final id in ['first', 'second'])
        AssistantServerMessage(
          message: AssistantMessage(
            id: id,
            content: content,
            role: 'assistant',
            model: 'codex',
          ),
        ),
    ];
    bridge.emitMessage(const StatusMessage(status: ProcessStatus.idle));
    for (final message in messages) {
      bridge.emitMessage(message);
    }
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: BlocProvider.value(
            value: cubit,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final message in messages)
                    ServerMessageWidget(message: message, isCodex: true),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(AskUserQuestionWidget), findsOneWidget);
    expect(find.byType(QuestionAnswerTranscriptBubble), findsOneWidget);
    expect(find.text('Answered'), findsNothing);
    final answer = find.descendant(
      of: find.byType(AskUserQuestionWidget),
      matching: find.text('There'),
    );
    await tester.ensureVisible(answer);
    await tester.tap(answer);
    await tester.pump();
    await tester.pump();
    final cards = tester
        .widgetList<QuestionAnswerTranscriptBubble>(
          find.byType(QuestionAnswerTranscriptBubble),
        )
        .toList();
    expect(cards.map((c) => c.showAnswered), [false, true]);
    expect(
      cards.last.transcript.questions.single.options.last.selected,
      isTrue,
    );
  });

  test('quotes skill names literally even on retry', () async {
    final bridge = MockBridgeService()..inputDelivery = true;
    final streaming = StreamingStateCubit();
    final cubit = ChatSessionCubit(
      sessionId: 's',
      provider: Provider.codex,
      bridge: bridge,
      streamingCubit: streaming,
    );
    addTearDown(() async {
      await cubit.close();
      await streaming.close();
      bridge.dispose();
    });
    bridge.emitMessage(const StatusMessage(status: ProcessStatus.idle));
    bridge.emitMessage(
      const SystemMessage(
        subtype: 'supported_commands',
        provider: 'codex',
        skills: ['foo'],
        skillMetadata: [
          CodexSkillMetadata(
            name: 'foo',
            path: '/tmp/foo/SKILL.md',
            description: 'Foo',
          ),
        ],
      ),
    );
    await pumpEventQueue();
    expect(cubit.toNativeSkillTriggers('/foo test'), r'$foo test');
    const question = {'id': '0', 'question': r'Use /foo or $foo?'};
    await cubit.answerAsyncQuestions([question], '/foo');
    final input = jsonDecode(bridge.sentMessages.last.toJson());
    expect(input['text'], '> Use /foo or \$foo?\n\n/foo');
    expect(input['skills'], isNull);
    bridge.emitMessage(
      InputRejectedMessage(
        sessionId: 's',
        clientMessageId: input['clientMessageId'],
      ),
    );
    await pumpEventQueue();
    final failed = cubit.state.entries.whereType<UserChatEntry>().single;
    expect(await cubit.retryMessage(failed), isTrue);
    final retry = jsonDecode(bridge.sentMessages.last.toJson());
    expect(retry['text'], input['text']);
    expect(retry['skills'], isNull);
    expect(retry['delivery'], 'steer');
  });

  test('a longer form with the same first question has its own answer', () {
    const first = [
      {'id': '0', 'question': 'Where?'},
    ];
    const second = [
      ...first,
      {'id': '1', 'question': 'When?'},
    ];
    ServerChatEntry question(String id, List<Map<String, dynamic>> items) =>
        ServerChatEntry(
          AssistantServerMessage(
            message: AssistantMessage(
              id: id,
              role: 'assistant',
              model: '',
              content: [
                TextContent(text: id, asyncInput: {'questions': items}),
              ],
            ),
          ),
        );
    final entries = <ChatEntry>[
      question('one', first),
      question('two', second),
      UserChatEntry('> Where?\n\nHere\n\n> When?\n\nNow'),
    ];
    expect(findAsyncAnswer(entries, 'one', const {}, first), noAsyncAnswer);
    expect(findAsyncAnswer(entries, 'two', const {}, second).quote, isNotNull);
    entries.add(UserChatEntry('> Where?\n\nHome'));
    expect(
      findAsyncAnswer(entries, 'one', const {}, first).quote,
      '> Where?\n\nHome',
    );
  });

  test('quotes each question with its corresponding answer', () async {
    final bridge = MockBridgeService();
    final streaming = StreamingStateCubit();
    final cubit = ChatSessionCubit(
      sessionId: 's',
      provider: Provider.codex,
      bridge: bridge,
      streamingCubit: streaming,
    );
    await cubit.answerAsyncQuestions([
      {'id': '0', 'question': 'Where?'},
      {'id': '1', 'question': 'When?'},
    ], '{"answers":{"1":"Now","0":"Here"}}');
    expect(
      jsonDecode(bridge.sentMessages.last.toJson())['text'],
      '> Where?\n\nHere\n\n> When?\n\nNow',
    );
    await cubit.close();
    await streaming.close();
    bridge.dispose();
  });

  test(
    'matches all quoted questions in order and preserves multiline answers',
    () {
      const questions = [
        {'id': '0', 'question': 'Where?'},
        {'id': '1', 'question': 'When?'},
      ];
      const input = {'questions': questions};
      final sent = formatAsyncAnswer(
        questions,
        jsonEncode({
          'answers': {'0': 'Other', '1': 'Later\n\nAfter lunch'},
        }),
      );
      final question = ServerChatEntry(
        const AssistantServerMessage(
          message: AssistantMessage(
            id: 'form',
            role: 'assistant',
            model: '',
            content: [TextContent(text: 'Where?\n\nWhen?', asyncInput: input)],
          ),
        ),
      );
      final entries = <ChatEntry>[
        UserChatEntry(sent),
        question,
        UserChatEntry('> Where?\n\nPartial answer'),
        UserChatEntry(sent, status: MessageStatus.failed),
      ];
      expect(findAsyncAnswer(entries, 'form', input, questions), noAsyncAnswer);
      entries.add(UserChatEntry(sent, status: MessageStatus.sent));
      final quote = findAsyncAnswer(entries, 'form', input, questions).quote;
      expect(quote, sent);
      final transcript = asyncQuestionTranscript(questions, quote);
      expect(transcript.questions.map((q) => q.freeTextAnswer), [
        'Other',
        'Later\n\nAfter lunch',
      ]);
    },
  );

  testWidgets(
    'read-only history assigns a quote to the most recent repeated question',
    (tester) async {
      final stream = StreamController<ServerMessage>.broadcast();
      final requests = <Map<String, dynamic>>[];
      final history = SessionTranscriptCubit(
        messages: stream.stream,
        sessionId: 's',
        untilLatestCompaction: false,
        send: (m) => requests.add(jsonDecode(m.toJson())),
      )..load();
      addTearDown(history.close);
      addTearDown(stream.close);
      const input = {
        'questions': [
          {
            'id': '0',
            'question': 'Which?',
            'options': [
              {'label': 'Yes'},
              {'label': 'No'},
            ],
          },
        ],
      };
      const question = TextContent(
        text: 'Which?\n- Yes\n- No',
        asyncInput: input,
      );
      stream.add(
        SessionTranscriptMessage(
          sessionId: 's',
          provider: 'codex',
          startIndex: 0,
          endIndex: 3,
          total: 3,
          requestId: requests.single['requestId'],
          messages: const [
            PastMessage(
              role: 'assistant',
              uuid: 'previous',
              content: [question],
            ),
            PastMessage(
              role: 'assistant',
              uuid: 'repeated',
              content: [question],
            ),
            PastMessage(
              role: 'user',
              content: [TextContent(text: '> Which?\n\nNo')],
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.darkTheme,
          home: Scaffold(
            body: BlocProvider.value(
              value: history,
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    for (final entry in history.state.entries)
                      ChatEntryWidget(entry: entry, isCodex: true),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final cards = tester
          .widgetList<QuestionAnswerTranscriptBubble>(
            find.byType(QuestionAnswerTranscriptBubble),
          )
          .toList();
      expect(cards, hasLength(2));
      expect(cards.first.showAnswered, isFalse);
      expect(cards.last.showAnswered, isTrue);
      expect(
        cards.last.transcript.questions.single.options.last.selected,
        isTrue,
      );
      expect(find.byType(AskUserQuestionWidget), findsNothing);
      expect(find.text('Which?\n- Yes\n- No'), findsNothing);
      expect(requests, hasLength(1));
    },
  );
}
