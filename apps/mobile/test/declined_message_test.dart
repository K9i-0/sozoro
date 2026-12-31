import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/error_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'chat_screen/helpers/chat_test_helpers.dart' show MockBridgeService;

const _refusal = ErrorMessage(
  message: 'Claude declined this message.',
  errorCode: 'request_refused',
);

class _Bridge extends MockBridgeService {
  bool newBridge = true;
  int interrupts = 0;
  @override
  Set<Provider> availableOptionalProviders = {};

  @override
  bool get supportsMessageEdit => newBridge;
  @override
  bool get supportsClaudeSessionSettings => newBridge;
  @override
  bool get supportsSessionHandoff => newBridge;
  @override
  List<ClaudeModelOption> get claudeModelOptions => const [
    ClaudeModelOption(value: 'opus', displayName: 'Opus'),
    ClaudeModelOption(value: 'haiku', displayName: 'Haiku'),
  ];

  @override
  void interrupt(
    String sessionId, {
    bool retract = false,
    InterruptTarget? target,
  }) => interrupts++;

  List<Map<String, dynamic>> sent(String type) => [
    for (final message in sentMessages)
      if (message.type == type)
        jsonDecode(message.toJson()) as Map<String, dynamic>,
  ];
}

void main() {
  late _Bridge bridge;
  late ChatSessionCubit chat;

  late ValueNotifier<bool> showCard;

  setUp(() {
    bridge = _Bridge();
    showCard = ValueNotifier(true);
  });

  Future<void> receive(WidgetTester tester, ServerMessage message) async {
    bridge.emitMessage(message, sessionId: 'me');
    await tester.pumpAndSettle();
  }

  Future<void> userMessage(WidgetTester tester, String text, String uuid) =>
      receive(
        tester,
        ServerMessage.fromJson({
          'type': 'user_input',
          'text': text,
          'userMessageUuid': uuid,
        }),
      );

  /// What the Bridge says about a change of the settings.
  Future<void> settings(WidgetTester tester, {bool rejected = false}) async {
    if (rejected) {
      await receive(
        tester,
        const ErrorMessage(
          message: 'No such model',
          errorCode: 'set_claude_settings_rejected',
        ),
      );
    }
    await receive(
      tester,
      SystemMessage(
        subtype: 'claude_settings',
        model: rejected ? 'opus' : 'haiku',
      ),
    );
  }

  Future<void> status(WidgetTester tester, ProcessStatus status) =>
      receive(tester, StatusMessage(status: status));

  /// A chat in which 'Do it' was declined.
  Future<void> pump(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({'settings_show_copilot_tab': true});
    final prefs = await SharedPreferences.getInstance();
    final streaming = StreamingStateCubit();
    chat = ChatSessionCubit(
      sessionId: 'me',
      bridge: bridge,
      provider: Provider.claude,
      streamingCubit: streaming,
    );
    addTearDown(() async {
      await chat.close();
      await streaming.close();
      bridge.dispose();
    });
    await tester.pumpWidget(
      RepositoryProvider<BridgeService>.value(
        value: bridge,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<SettingsCubit>(create: (_) => SettingsCubit(prefs)),
            BlocProvider<ChatSessionCubit>.value(value: chat),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Scaffold(
              body: ValueListenableBuilder(
                valueListenable: showCard,
                builder: (_, show, _) => show
                    ? const ErrorBubble(message: _refusal)
                    : const SizedBox(),
              ),
            ),
          ),
        ),
      ),
    );
    await userMessage(tester, 'Hello', 'u1');
    await userMessage(tester, 'Do it', 'u2');
    await receive(tester, _refusal);
    await status(tester, ProcessStatus.idle);
  }

  final edit = find.byKey(const ValueKey('declined_edit_button'));
  final model = find.byKey(const ValueKey('declined_model_button'));
  final handOff = find.byKey(const ValueKey('declined_handoff_button'));
  final notSent = find.text('The message was not sent. Please try again.');
  final stopsWork = find.text(
    'Sending it stops the work that is still running.',
  );

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('restores the edit when the Bridge rejects the resend', (
    tester,
  ) async {
    await pump(tester);
    final returned = <String>[];
    final sub = chat.retractedInputs.listen(
      (input) => returned.add(input.text),
    );
    addTearDown(sub.cancel);
    await tap(tester, edit);
    await tester.enterText(
      find.byKey(const ValueKey('declined_edit_field')),
      'Revised',
    );
    await tester.pump();
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    await receive(
      tester,
      const ErrorMessage(message: 'Busy', errorCode: 'edit_message_failed'),
    );
    expect(returned, ['Revised']);
  });

  testWidgets('sends the edited message in place of the declined one', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, edit);
    expect(find.text('Do it'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('declined_edit_field')),
      'Do it gently',
    );
    await tester.pump();
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));

    final sent = bridge.sent('edit_message').single;
    expect(sent['targetUuid'], 'u2');
    expect(sent['text'], 'Do it gently');
    expect(bridge.interrupts, 0);
    // The answer to the new message may be fine.
    expect(edit, findsNothing);
  });

  testWidgets('sends the message again to another model', (tester) async {
    await pump(tester);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    expect(bridge.sent('set_claude_settings').single['model'], 'haiku');
    // Sent for another reason, before the change.
    await receive(
      tester,
      const SystemMessage(subtype: 'claude_settings', model: 'opus'),
    );
    expect(bridge.sent('edit_message'), isEmpty);
    await settings(tester);
    expect(bridge.sent('edit_message').single['text'], 'Do it');
  });

  testWidgets('asks when work starts while the model changes', (tester) async {
    await pump(tester);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    await status(tester, ProcessStatus.running);
    await settings(tester);
    expect(stopsWork, findsOneWidget);
    expect(bridge.interrupts, 0);
  });

  testWidgets('sends the message also when the card is scrolled away', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    showCard.value = false;
    await tester.pumpAndSettle();
    expect(model, findsNothing);
    await settings(tester);
    expect(bridge.sent('edit_message').single['text'], 'Do it');
  });

  testWidgets('sends nothing when the model cannot be changed', (tester) async {
    await pump(tester);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    await settings(tester, rejected: true);
    expect(bridge.sent('edit_message'), isEmpty);
    expect(notSent, findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('waits on when another setting cannot be changed', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    await receive(
      tester,
      const ErrorMessage(
        message: 'No such mode',
        errorCode: 'set_permission_mode_rejected',
      ),
    );
    expect(notSent, findsNothing);
    await settings(tester);
    expect(bridge.sent('edit_message').single['text'], 'Do it');
  });

  testWidgets('keeps what was said while the message was edited', (
    tester,
  ) async {
    await pump(tester);
    final returned = <String>[];
    final sub = chat.retractedInputs.listen(
      (input) => returned.add(input.text),
    );
    addTearDown(sub.cancel);
    await tap(tester, edit);
    await tester.enterText(
      find.byKey(const ValueKey('declined_edit_field')),
      'Do that',
    );
    await userMessage(tester, 'From another device', 'u3');
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    expect(bridge.sent('edit_message'), isEmpty);
    expect(notSent, findsOneWidget);
    // For the composer.
    expect(returned, ['Do that']);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('asks again when work starts while the message is edited', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, edit);
    await tester.enterText(
      find.byKey(const ValueKey('declined_edit_field')),
      'Do that',
    );
    await status(tester, ProcessStatus.running);
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    expect(stopsWork, findsOneWidget);
    expect(find.text('Do that'), findsOneWidget);
    expect(bridge.interrupts, 0);
  });

  testWidgets('hands over with the declined message', (tester) async {
    bridge.availableOptionalProviders = {Provider.copilot};
    await pump(tester);
    await tap(tester, handOff);
    await tap(tester, find.byKey(const ValueKey('declined_handoff_codex')));
    expect(find.text('Do it'), findsOneWidget);
    showCard.value = false;
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('handoff_confirm_button')));
    final sent = bridge.sent('handoff_session').single;
    expect(sent['targetProvider'], 'codex');
    expect(sent['instruction'], 'Do it');
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('asks before it stops work in the background', (tester) async {
    await pump(tester);
    await status(tester, ProcessStatus.running);
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    expect(stopsWork, findsOneWidget);
    expect(bridge.sent('set_claude_settings'), isEmpty);
    expect(bridge.interrupts, 0);
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    await settings(tester);
    expect(bridge.interrupts, 1);
    expect(bridge.sent('edit_message'), isEmpty);
    await status(tester, ProcessStatus.idle);
    expect(bridge.sent('edit_message').single['targetUuid'], 'u2');
  });

  testWidgets('asks before the restart ends a background command', (
    tester,
  ) async {
    await pump(tester);
    await receive(
      tester,
      const BackgroundTasksMessage(
        tasks: [BackgroundTaskInfo(taskId: 'b1', taskType: 'local_bash')],
      ),
    );
    await tap(tester, model);
    await tap(tester, find.byKey(const ValueKey('pick_model_haiku')));
    expect(stopsWork, findsOneWidget);
    expect(bridge.sent('set_claude_settings'), isEmpty);
    expect(bridge.sent('edit_message'), isEmpty);
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    await settings(tester);
    expect(bridge.interrupts, 0);
    expect(bridge.sent('edit_message').single['text'], 'Do it');
  });

  testWidgets('says so when the work does not stop', (tester) async {
    await pump(tester);
    await status(tester, ProcessStatus.running);
    await tap(tester, edit);
    await tap(tester, find.byKey(const ValueKey('declined_send_button')));
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(bridge.sent('edit_message'), isEmpty);
    expect(notSent, findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });

  testWidgets('goes after another message', (tester) async {
    await pump(tester);
    expect(edit, findsOneWidget);
    await userMessage(tester, '/review', 'u3');
    expect(find.text('Claude declined this message.'), findsOneWidget);
    for (final button in [edit, model, handOff]) {
      expect(button, findsNothing);
    }
  });

  testWidgets('offers only what the Bridge can do', (tester) async {
    bridge.newBridge = false;
    await pump(tester);
    for (final button in [edit, model, handOff]) {
      expect(button, findsNothing);
    }
  });
}
