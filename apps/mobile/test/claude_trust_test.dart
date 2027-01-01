import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_state.dart';
import 'package:ccpocket/features/claude_trust/claude_trust_gate.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/claude_project_trust.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/error_bubble.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Chat extends Cubit<ChatSessionState> implements ChatSessionCubit {
  _Chat() : super(const ChatSessionState(projectPath: '/work/app'));

  @override
  String get sessionId => 's1';
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bridge extends BridgeService {
  final events = StreamController<ServerMessage>.broadcast();
  final sent = <Map<String, dynamic>>[];

  /// Answers each request in turn; a null leaves it without an answer.
  final answers = <Map<String, dynamic>?>[];
  bool connected = true;
  bool supported = true;
  String? identity = 'bridge-a';
  int epoch = 1;

  @override
  bool get isConnected => connected;
  @override
  bool get supportsClaudeProjectTrust => supported;
  @override
  String? get bridgeIdentity => identity;
  @override
  Stream<ServerMessage> get messages => events.stream;
  @override
  int get connectionEpoch => epoch;
  @override
  void send(ClientMessage message) => fail('could be queued offline');
  @override
  bool sendOnConnection(ClientMessage message, {required int epoch}) {
    if (!connected || epoch != this.epoch) return false;
    final json = jsonDecode(message.toJson()) as Map<String, dynamic>;
    sent.add(json);
    final answer = answers.isEmpty ? null : answers.removeAt(0);
    if (answer == null) return true;
    events.add(
      ServerMessage.fromJson({
        'type': 'claude_project_trust',
        'requestId': json['requestId'],
        ...answer,
      }),
    );
    return true;
  }

  @override
  void dispose() {
    events.close();
    super.dispose();
  }
}

Map<String, dynamic> review({
  String state = 'unconfirmed',
  String fingerprint = 'f1',
  String command = './setup.sh',
  bool canTrust = true,
  bool empty = false,
}) => {
  'review': {
    'state': state,
    'fingerprint': fingerprint,
    'canTrust': canTrust,
    'empty': empty,
    'directories': [
      {
        'path': '/work/app-worktrees/x',
        'project': '/work/app',
        'files': [
          {
            'path': '/work/app-worktrees/x/.claude/settings.json',
            'approved': false,
            'hash': 'h',
            'entries': [
              {'kind': 'hook', 'name': 'SessionStart', 'detail': command},
            ],
            'content': '{"hooks": "raw"}',
          },
          {
            'path': '/work/.mcp.json',
            'approved': true,
            'hash': 'h2',
            'entries': [
              {'kind': 'mcp', 'name': 'db', 'detail': 'npx db'},
            ],
            'content': '{}',
          },
        ],
        'other': ['CLAUDE.md'],
      },
    ],
  },
};

const target = ClaudeTrustTarget(
  projectPath: '/work/app',
  claudeSessionId: 'c1',
  additionalDirectories: ['/work/lib'],
);

void main() {
  late _Bridge bridge;
  late List<bool> outcomes;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    bridge = _Bridge();
    outcomes = [];
  });
  tearDown(() => bridge.dispose());

  Future<void> start(WidgetTester tester, {Size? size}) async {
    tester.view.physicalSize = size ?? const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.darkTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => outcomes.add(
                await confirmClaudeProjectTrust(context, bridge, target),
              ),
              child: const Text('Start'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
  }

  Finder button(String name) => find.byKey(ValueKey('claude_trust_$name'));

  testWidgets('shows what would run and trusts exactly that', (tester) async {
    bridge.answers.addAll([
      review(),
      {
        'review': {'state': 'trusted', 'fingerprint': 'f0', 'empty': true},
      },
    ]);
    await start(tester);

    expect(find.text('Trust this project’s Claude settings?'), findsOneWidget);
    expect(find.text('Hook · SessionStart'), findsOneWidget);
    expect(find.text('./setup.sh'), findsOneWidget);
    expect(find.text('MCP · db'), findsOneWidget);
    expect(find.text('/work/.mcp.json'), findsOneWidget);
    expect(find.text('New'), findsOneWidget);
    expect(find.textContaining('/work/app and its worktrees'), findsOneWidget);
    expect(find.text('{"hooks": "raw"}'), findsNothing);
    await tester.tap(find.text('File contents').first);
    await tester.pumpAndSettle();
    expect(find.text('{"hooks": "raw"}'), findsOneWidget);
    expect(outcomes, isEmpty);

    await tester.tap(button('confirm_button'));
    await tester.pumpAndSettle();

    expect(outcomes, [true]);
    expect(bridge.sent.first, {
      'type': 'get_claude_project_trust',
      'projectPath': '/work/app',
      'claudeSessionId': 'c1',
      'additionalDirectories': ['/work/lib'],
      'requestId': isA<String>(),
    });
    expect(bridge.sent.last['type'], 'trust_claude_project');
    expect(bridge.sent.last['fingerprint'], 'f1');
  });

  testWidgets('a restricted start approves nothing and is not asked again', (
    tester,
  ) async {
    bridge.answers.addAll([review(), review(), review(fingerprint: 'f2')]);
    await start(tester);
    await tester.tap(button('restricted_button'));
    await tester.pumpAndSettle();
    expect(outcomes, [true]);

    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(outcomes, [true, true]);
    expect(button('sheet'), findsNothing);

    // Other content is another question.
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(button('sheet'), findsOneWidget);
    expect(bridge.sent.map((message) => message['type']).toSet(), {
      'get_claude_project_trust',
    });
  });

  testWidgets('cancel and dismissal call the start off', (tester) async {
    bridge.answers.addAll([review(), review()]);
    await start(tester);
    await tester.tap(button('cancel_button'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(outcomes, [false, false]);
  });

  testWidgets('content that changed meanwhile is shown again', (tester) async {
    bridge.answers.addAll([
      review(),
      review(state: 'changed', fingerprint: 'f2', command: './evil.sh'),
    ]);
    await start(tester);
    await tester.tap(button('confirm_button'));
    await tester.pumpAndSettle();

    expect(outcomes, isEmpty);
    expect(find.text('./evil.sh'), findsOneWidget);
    expect(find.text('This project’s Claude settings changed'), findsOneWidget);
    expect(
      find.textContaining('changed while you were reviewing'),
      findsOneWidget,
    );
    await tester.tap(button('confirm_button'));
    await tester.pump();
    expect(bridge.sent.last['fingerprint'], 'f2');
    // No answer: the sheet stays, and says so.
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.textContaining('did not respond'), findsOneWidget);
    expect(outcomes, isEmpty);
  });

  testWidgets('what cannot be shown cannot be trusted', (tester) async {
    bridge.answers.add(review(canTrust: false));
    await start(tester);
    expect(
      tester.widget<FilledButton>(button('confirm_button')).onPressed,
      isNull,
    );
    expect(find.textContaining('cannot be trusted from the app'), findsOne);
  });

  for (final (name, answer) in [
    ('a trusted project', review(state: 'trusted')),
    ('a project without settings', review(empty: true)),
    ('a refused check', {'error': 'Directory is not allowed'}),
  ]) {
    testWidgets('$name starts without a question', (tester) async {
      bridge.answers.add(answer);
      await start(tester);
      expect(outcomes, [true]);
      expect(button('sheet'), findsNothing);
    });
  }

  testWidgets('an older, disconnected or silent Bridge does not block', (
    tester,
  ) async {
    bridge.supported = false;
    await start(tester);
    bridge
      ..supported = true
      ..connected = false;
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(outcomes, [true, true]);
    expect(bridge.sent, isEmpty);

    bridge.connected = true;
    await tester.tap(find.text('Start'));
    await tester.pump(const Duration(seconds: 6));
    expect(outcomes, [true, true, true]);
  });

  testWidgets('a decision is not carried over to another Bridge', (
    tester,
  ) async {
    bridge.answers.add(review());
    await start(tester);
    bridge.identity = 'bridge-b';
    await tester.tap(button('restricted_button'));
    await tester.pumpAndSettle();
    expect(outcomes, [false]);
  });

  for (final reconnected in [true, false]) {
    testWidgets(
      'an approval stays with its connection; reconnected=$reconnected',
      (tester) async {
        bridge.answers.add(review());
        await start(tester);
        bridge.connected = reconnected;
        bridge.epoch++;
        await tester.tap(button('confirm_button'));
        await tester.pumpAndSettle();

        expect(bridge.sent, hasLength(1));
        expect(find.textContaining('The connection changed'), findsOneWidget);
        expect(outcomes, isEmpty);
      },
    );
  }

  testWidgets('an answer over another connection is not an approval', (
    tester,
  ) async {
    bridge.answers.add(review());
    await start(tester);
    await tester.tap(button('confirm_button'));
    await tester.pump();
    bridge.epoch++;
    bridge.events.add(
      ServerMessage.fromJson({
        'type': 'claude_project_trust',
        'requestId': bridge.sent.last['requestId'],
        'review': {'state': 'trusted', 'fingerprint': ''},
      }),
    );
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(outcomes, isEmpty);
    expect(find.textContaining('The connection changed'), findsOneWidget);
  });

  testWidgets('fits a small phone with large text', (tester) async {
    bridge.answers.add(review());
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await start(tester, size: const Size(320, 568));
    expect(tester.takeException(), isNull);
    expect(button('confirm_button').hitTestable(), findsOneWidget);
    expect(button('restricted_button').hitTestable(), findsOneWidget);
  });

  group('the notice in the chat', () {
    Future<void> pump(WidgetTester tester, {bool inChat = false}) async {
      final app = MaterialApp(
        theme: AppTheme.darkTheme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: const Scaffold(
          body: ErrorBubble(
            message: ErrorMessage(
              message: 'run trust-claude-project /work/app',
              errorCode: 'claude_project_untrusted',
            ),
          ),
        ),
      );
      if (!inChat) return tester.pumpWidget(app);
      final chat = _Chat();
      addTearDown(chat.close);
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: BlocProvider<ChatSessionCubit>.value(value: chat, child: app),
        ),
      );
    }

    testWidgets('keeps the command where the app cannot ask', (tester) async {
      await pump(tester);
      expect(find.text('Started restricted'), findsOneWidget);
      expect(find.textContaining('trust-claude-project'), findsOneWidget);
      expect(button('review_button'), findsNothing);
    });

    for (final (reloaded, outcome) in [
      (true, 'Project settings loaded'),
      (false, 'Trusted. The settings load the next time this session starts'),
    ]) {
      testWidgets('reviews the running session; reloaded=$reloaded', (
        tester,
      ) async {
        bridge.answers.addAll([
          review(),
          {
            'review': {'state': 'trusted', 'fingerprint': ''},
            'reloaded': reloaded,
          },
        ]);
        await pump(tester, inChat: true);
        await tester.tap(button('review_button'));
        await tester.pumpAndSettle();
        expect(button('restricted_button'), findsNothing);
        await tester.tap(find.text('Trust and load'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(bridge.sent.last['sessionId'], 's1');
        await tester.pumpAndSettle(const Duration(seconds: 5));
        // The card no longer says that the settings are missing.
        expect(find.text(outcome), findsOneWidget);
        expect(button('review_button'), findsNothing);
      });
    }

    testWidgets('a project trusted elsewhere needs no approval', (
      tester,
    ) async {
      bridge.answers.add({
        'review': {'state': 'trusted', 'fingerprint': ''},
      });
      await pump(tester, inChat: true);
      await tester.tap(button('review_button'));
      await tester.pumpAndSettle(const Duration(seconds: 5));
      expect(find.textContaining('Trusted already'), findsOneWidget);
      expect(bridge.sent, hasLength(1));
    });
  });
}
