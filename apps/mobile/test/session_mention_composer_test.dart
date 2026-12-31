import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/chat_session/widgets/chat_input_with_overlays.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/completion_usage_store.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/utils/composer_tokens.dart';
import 'package:ccpocket/widgets/chat_input_bar.dart';
import 'package:ccpocket/widgets/slash_command_overlay.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

import 'chat_screen/helpers/chat_test_helpers.dart' show MockBridgeService;

class _Bridge extends MockBridgeService {
  _Bridge({required this.messaging});
  bool messaging;
  bool anyProject = false;

  @override
  bool get supportsSessionMessaging => messaging;

  @override
  bool get supportsSessionMessagingAnyProject => anyProject;
}

/// Feeds [CompletionUsageStore] and keeps what it sends.
class _UsageBridge extends BridgeService {
  final stateMessages = StreamController<ServerMessage>.broadcast(sync: true);
  final sent = <Object?>[];

  @override
  Stream<ServerMessage> get sharedStateMessages => stateMessages.stream;
  @override
  bool get supportsCompletionUsage => true;
  @override
  void send(ClientMessage message) => sent.add(jsonDecode(message.toJson()));
}

SessionInfo _session(
  String id, {
  String? name,
  String provider = 'claude',
  String projectPath = '/work/app',
}) {
  return SessionInfo.fromJson({
    'id': id,
    'provider': provider,
    'projectPath': projectPath,
    'status': 'idle',
    'createdAt': '2026-12-01T00:00:00.000Z',
    'lastActivityAt': '2026-12-01T00:00:00.000Z',
    'gitBranch': 'main',
    'lastMessage': '',
    'name': ?name,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const nativePasteChannel = MethodChannel('ccpocket/native_paste_bridge');

  Future<
    ({
      ComposerTextEditingController input,
      _Bridge bridge,
      StreamController<List<SessionInfo>> sessionListController,
    })
  >
  pumpComposer(
    WidgetTester tester, {
    required bool messaging,
    List<SessionInfo>? sessions,
    String? initialProjectPath,
    SessionWorkspaceInfo? workspace,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativePasteChannel, (_) async => null);
    final bridge = _Bridge(messaging: messaging);
    final sessionListController =
        StreamController<List<SessionInfo>>.broadcast();
    final streaming = StreamingStateCubit();
    final chat = ChatSessionCubit(
      sessionId: 'me',
      bridge: bridge,
      streamingCubit: streaming,
      initialProjectPath: initialProjectPath,
    );
    final input = ComposerTextEditingController();
    addTearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(nativePasteChannel, null);
      await sessionListController.close();
      await chat.close();
      await streaming.close();
      bridge.dispose();
      input.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: MultiRepositoryProvider(
          providers: [
            RepositoryProvider<BridgeService>.value(value: bridge),
            RepositoryProvider<DraftService>.value(value: DraftService(prefs)),
            RepositoryProvider<PromptHistoryService>.value(
              value: PromptHistoryService(DatabaseService()),
            ),
          ],
          child: MultiBlocProvider(
            providers: [
              BlocProvider<SettingsCubit>(create: (_) => SettingsCubit(prefs)),
              BlocProvider<FileListCubit>(
                create: (_) => FileListCubit(const [], bridge.fileList),
              ),
              BlocProvider<ActiveSessionsCubit>(
                create: (_) => ActiveSessionsCubit(
                  sessions ??
                      [
                        _session('me'),
                        _session('aa11', name: 'Render', provider: 'codex'),
                      ],
                  sessionListController.stream,
                ),
              ),
              BlocProvider<ChatSessionCubit>.value(value: chat),
            ],
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: ChatInputWithOverlays(
                  sessionId: 'me',
                  workspace: workspace,
                  status: ProcessStatus.idle,
                  onGoToLatest: () {},
                  inputController: input,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return (
      input: input,
      bridge: bridge,
      sessionListController: sessionListController,
    );
  }

  testWidgets('offers the other sessions after @ and inserts the name', (
    tester,
  ) async {
    final (:input, bridge: _, sessionListController: _) = await pumpComposer(
      tester,
      messaging: true,
    );
    await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
    await tester.pump();

    expect(find.text('@Render'), findsOneWidget);
    expect(find.text('Codex'), findsOneWidget);

    await tester.tap(find.text('@Render'));
    await tester.pump();
    expect(input.text, '@Render ');
  });

  testWidgets(
    'highlights multi-word session mention after selection in composer',
    (tester) async {
      final (:input, bridge: _, sessionListController: _) = await pumpComposer(
        tester,
        messaging: true,
        sessions: [
          _session('me'),
          _session('aa11', name: 'App Release Process', provider: 'codex'),
        ],
      );
      await tester.enterText(
        find.byKey(const ValueKey('message_input')),
        '@App',
      );
      await tester.pump();

      expect(find.text('@App Release Process'), findsOneWidget);
      await tester.tap(find.text('@App Release Process'));
      await tester.pump();
      expect(input.text, '@App Release Process ');

      final context = tester.element(
        find.byKey(const ValueKey('message_input')),
      );
      final palette = ComposerTokenPalette.fromTheme(Theme.of(context));
      final span = input.buildTextSpan(
        context: context,
        style: const TextStyle(fontSize: 14),
        withComposing: false,
      );
      final children = span.children!.whereType<TextSpan>().toList();
      expect(
        children.any(
          (child) =>
              child.text == '@App Release Process' &&
              child.style?.backgroundColor ==
                  palette.sessions[Provider.codex]!.background &&
              child.style?.color ==
                  palette.sessions[Provider.codex]!.foreground,
        ),
        isTrue,
      );
    },
  );

  testWidgets('offers no sessions when the Bridge has no session messaging', (
    tester,
  ) async {
    await pumpComposer(tester, messaging: false);
    await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
    await tester.pump();

    expect(find.text('@Render'), findsNothing);
  });

  testWidgets(
    'offers peer sessions immediately before current session appears in ActiveSessionsCubit',
    (tester) async {
      await pumpComposer(
        tester,
        messaging: true,
        initialProjectPath: '/work/app',
        sessions: [_session('aa11', name: 'Render', provider: 'codex')],
      );
      await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
      await tester.pump();

      expect(find.text('@Render'), findsOneWidget);
    },
  );

  testWidgets(
    'opens mention overlay automatically when session candidates arrive after typing @',
    (tester) async {
      final (input: _, bridge: _, :sessionListController) = await pumpComposer(
        tester,
        messaging: true,
        initialProjectPath: '/work/app',
        sessions: const [],
      );
      await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
      await tester.pump();
      expect(find.text('@Render'), findsNothing);

      sessionListController.add([
        _session('me'),
        _session('aa11', name: 'Render', provider: 'codex'),
      ]);
      await tester.pump();
      await tester.pump();

      expect(find.text('@Render'), findsOneWidget);
    },
  );

  testWidgets(
    'updates session mentions when session_messaging_v1 arrives on a later session_list',
    (tester) async {
      final (input: _, :bridge, :sessionListController) = await pumpComposer(
        tester,
        messaging: false,
        initialProjectPath: '/work/app',
        sessions: const [],
      );
      await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
      await tester.pump();
      expect(find.text('@Render'), findsNothing);

      bridge.messaging = true;
      sessionListController.add([
        _session('me'),
        _session('aa11', name: 'Render', provider: 'codex'),
      ]);
      await tester.pump();
      await tester.pump();

      expect(find.text('@Render'), findsOneWidget);
    },
  );

  testWidgets(
    'offers sessions of other projects only when the Bridge delivers to them',
    (tester) async {
      final (input: _, :bridge, :sessionListController) = await pumpComposer(
        tester,
        messaging: true,
        initialProjectPath: '/work/app',
        sessions: const [],
      );
      final sessions = [
        _session('me'),
        _session('aa11', name: 'Render', provider: 'codex'),
        _session('bb22', name: 'Elsewhere', projectPath: '/work/other'),
      ];
      sessionListController.add(sessions);
      await tester.enterText(find.byKey(const ValueKey('message_input')), '@');
      await tester.pump();
      await tester.pump();
      expect(find.text('@Render'), findsOneWidget);
      expect(find.text('@Elsewhere'), findsNothing);

      bridge.anyProject = true;
      sessionListController.add([...sessions]);
      await tester.pump();
      await tester.pump();
      expect(find.text('@Render'), findsOneWidget);
      expect(find.text('@Elsewhere'), findsOneWidget);
    },
  );

  test('BridgeService exposes supportsSessionMessaging before emitting sessionList', () async {
    SharedPreferences.setMockInitialValues({});
    final (client, server) = fakes();
    final bridge = BridgeService(
      channelFactory: (_) => AdapterWebSocketChannel(client),
    );
    addTearDown(() async {
      bridge.dispose();
      try {
        await server.close();
      } catch (_) {}
    });

    var observedSupport = false;
    final received = Completer<void>();
    final sub = bridge.sessionList.listen((_) {
      observedSupport = bridge.supportsSessionMessaging;
      if (!received.isCompleted) received.complete();
    });
    addTearDown(sub.cancel);

    bridge.connect('ws://127.0.0.1:8765');
    server.sendText(
      jsonEncode({
        'type': 'session_list',
        'sessions': <dynamic>[],
        'protocolCapabilities': ['session_messaging_v1'],
      }),
    );
    await received.future.timeout(const Duration(seconds: 5));

    expect(observedSupport, isTrue);
  });

  for (final (text, candidate, replacement) in [
    ('/pl', '/plan', '/plan '),
    (r'$sk', r'$sketch', '/sketch '),
    ('@re', '@Render', '@Render '),
  ]) {
    testWidgets('keeps completion and accepts a tap while composing $text', (
      tester,
    ) async {
      final (:input, :bridge, sessionListController: _) = await pumpComposer(
        tester,
        messaging: true,
      );
      bridge.emitMessage(
        const SystemMessage(
          subtype: 'supported_commands',
          slashCommands: ['plan', 'sketch'],
        ),
      );
      await tester.pump();
      await tester.enterText(
        find.byKey(const ValueKey('message_input')),
        text[0],
      );
      await tester.pump();
      expect(find.text(candidate), findsOneWidget);
      input.value = TextEditingValue(
        text: text,
        selection: const TextSelection.collapsed(offset: 3),
        composing: const TextRange(start: 1, end: 3),
      );
      await tester.pump();
      expect(find.text(candidate), findsOneWidget);
      final sentBefore = bridge.sentMessages.length;
      await tester.tap(find.text(candidate));
      await tester.pump();
      expect(
        input.value,
        TextEditingValue(
          text: replacement,
          selection: TextSelection.collapsed(offset: replacement.length),
        ),
      );
      expect(find.text(candidate), findsNothing);
      expect(bridge.sentMessages, hasLength(sentBefore));
    });
  }

  testWidgets(
    'hides completion during conversion or edits inside a composing word',
    (tester) async {
      final (:input, bridge: _, sessionListController: _) = await pumpComposer(
        tester,
        messaging: true,
      );
      for (final text in ['/ぷ', '/co']) {
        await tester.enterText(
          find.byKey(const ValueKey('message_input')),
          '/',
        );
        await tester.pump();
        expect(find.byType(SlashCommandOverlay), findsOneWidget);
        input.value = TextEditingValue(
          text: text,
          selection: const TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 1, end: text.length),
        );
        await tester.pump();
        expect(find.byType(SlashCommandOverlay), findsNothing);
      }
    },
  );

  testWidgets('keeps matching mentions after an ASCII composition commits', (
    tester,
  ) async {
    final (:input, bridge: _, sessionListController: _) = await pumpComposer(
      tester,
      messaging: true,
    );
    input.value = const TextEditingValue(
      text: '@re',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 1, end: 3),
    );
    await tester.pump();
    expect(find.text('@Render'), findsOneWidget);
    input.clearComposing();
    await tester.pump();
    expect(find.text('@Render'), findsOneWidget);
  });

  testWidgets(
    'skips completion matching while IME is composing and opens after commit',
    (tester) async {
      final (:input, bridge: _, sessionListController: _) = await pumpComposer(
        tester,
        messaging: true,
      );

      // Simulate active IME composition over `/co`: overlay must stay closed.
      input.value = const TextEditingValue(
        text: '/co',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      );
      await tester.pump();
      expect(find.byType(SlashCommandOverlay), findsNothing);

      // Committing the IME text without changing characters evaluates `/co`.
      input.value = const TextEditingValue(
        text: '/co',
        selection: TextSelection.collapsed(offset: 3),
      );
      await tester.pump();
      expect(find.byType(SlashCommandOverlay), findsOneWidget);
    },
  );

  testWidgets(
    'does not rebuild ChatInputBar on unrelated ChatSessionCubit message updates',
    (tester) async {
      final (input: _, :bridge, sessionListController: _) = await pumpComposer(
        tester,
        messaging: false,
      );

      final initialInputBar = tester.widget<ChatInputBar>(
        find.byType(ChatInputBar),
      );

      bridge.emitMessage(
        const AssistantServerMessage(
          message: AssistantMessage(
            id: 'msg-1',
            role: 'assistant',
            content: [TextContent(text: 'Blender render progress 10%')],
            model: 'claude-sonnet-4-6',
          ),
        ),
      );
      bridge.emitMessage(
        const ToolResultMessage(
          toolUseId: 'tool-1',
          content: 'Rendered frame 1',
          toolName: 'Bash',
        ),
      );
      await tester.pump();

      expect(
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)),
        same(initialInputBar),
      );

      // Positive control: slashCommands update does rebuild the composer.
      bridge.emitMessage(
        const SystemMessage(
          subtype: 'supported_commands',
          slashCommands: ['review-pr'],
        ),
      );
      await tester.pump();

      expect(
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)),
        isNot(same(initialInputBar)),
      );
    },
  );

  testWidgets('often used commands come first and a choice is counted', (
    tester,
  ) async {
    final usageBridge = _UsageBridge();
    final store = CompletionUsageStore(bridge: usageBridge);
    CompletionUsageStore.instance = store;
    addTearDown(() {
      store.dispose();
      usageBridge.dispose();
    });
    usageBridge.stateMessages.add(
      SharedStateChangedMessage(
        key: 'completion_use/command:context',
        value: {'score': 3, 'usedAt': DateTime.now().millisecondsSinceEpoch},
      ),
    );
    final composer = await pumpComposer(tester, messaging: false);
    composer.input.value = const TextEditingValue(
      text: '/',
      selection: TextSelection.collapsed(offset: 1),
    );
    await tester.pumpAndSettle();

    final overlay = tester.widget<SlashCommandOverlay>(
      find.byType(SlashCommandOverlay),
    );
    expect(overlay.filteredCommands.map((c) => c.command).take(2), [
      '/context',
      '/compact',
    ]);

    overlay.onSelect(overlay.filteredCommands.first);
    await tester.pumpAndSettle();
    expect(composer.input.text, '/context ');
    expect(usageBridge.sent, [
      {'type': 'record_completion_use', 'kind': 'command', 'name': 'context'},
    ]);
  });
}
