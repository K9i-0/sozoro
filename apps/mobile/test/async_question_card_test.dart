import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_state.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/message_bubble.dart';
import 'package:ccpocket/features/chat_session/lite_mode_projection.dart';
import 'package:flutter_bloc/flutter_bloc.dart' show BlocProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'chat_session_cubit_test.dart' show MockBridgeService;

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
      expect(find.text('Which?'), findsOneWidget);
      expect(find.text('Which?\n- A\n- B'), findsNothing);
      await tester.tap(find.text('B'));
      await tester.pump();
      final input = bridge.sentMessages
          .map((m) => jsonDecode(m.toJson()))
          .singleWhere((m) => m['type'] == 'input');
      expect(input['text'], '> Which?\n\nB');
      expect(input['delivery'], 'steer');
    });
  }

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
}
