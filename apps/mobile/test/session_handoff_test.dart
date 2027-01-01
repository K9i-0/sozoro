import 'dart:convert';

import 'package:ccpocket/features/chat_session/session_handoff.dart';
import 'package:ccpocket/features/chat_session/widgets/usage_limit_panel.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:ccpocket/features/session_list/services/session_start_defaults_store.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/models/new_session_tab.dart';
import 'package:ccpocket/services/chat_message_handler.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/bubbles/handoff_bubble.dart';
import 'package:ccpocket/widgets/bubbles/user_bubble.dart';
import 'package:ccpocket/widgets/new_session_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(Widget child, {Locale locale = const Locale('en')}) {
  return MaterialApp(
    theme: AppTheme.darkTheme,
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    home: Scaffold(body: child),
  );
}

const _prompt =
    '[sozoro handoff: Claude Code → Codex]\n\n'
    'You are taking over a task from another coding agent (Claude Code).\n\n'
    '## Handoff note from Claude Code\n\nMarkup is done.';

const _noteRequest =
    '[sozoro handoff] This session is being handed over to Antigravity, '
    'another coding agent. It continues in the same working directory.';

const _legacyPrompt =
    '[ccpocket handoff: Claude Code → Codex]\n\n'
    'You are taking over a task from another coding agent (Claude Code).';

const _legacyNoteRequest =
    '[ccpocket handoff] This session is being handed over to Antigravity, '
    'another coding agent.';

void main() {
  group('protocol', () {
    test('handoff_session carries the target and the instruction', () {
      expect(
        jsonDecode(
          ClientMessage.handoffSession(
            's1',
            target: Provider.antigravity,
            instruction: 'Only write the tests.',
          ).toJson(),
        ),
        {
          'type': 'handoff_session',
          'sessionId': 's1',
          'targetProvider': 'antigravity',
          'instruction': 'Only write the tests.',
        },
      );
      expect(
        jsonDecode(
          ClientMessage.handoffSession(
            's1',
            target: Provider.codex,
            instruction: '',
          ).toJson(),
        ),
        {
          'type': 'handoff_session',
          'sessionId': 's1',
          'targetProvider': 'codex',
        },
      );
      expect(
        jsonDecode(
          ClientMessage.handoffSession(
            's1',
            target: Provider.codex,
            keepSource: true,
          ).toJson(),
        ),
        containsPair('keepSource', true),
      );
    });

    test('session_created reads the handoff flag', () {
      final created = ServerMessage.fromJson({
        'type': 'system',
        'subtype': 'session_created',
        'sessionId': 's2',
        'provider': 'codex',
        'sourceSessionId': 's1',
        'handoff': true,
      }) as SystemMessage;
      expect(created.handoff, isTrue);
      expect(created.sourceSessionId, 's1');

      final plain = ServerMessage.fromJson({
        'type': 'system',
        'subtype': 'session_created',
        'sessionId': 's2',
      }) as SystemMessage;
      expect(plain.handoff, isFalse);
    });

    test('an older Bridge gets the update hint', () {
      final update = ChatMessageHandler().handle(
        const ErrorMessage(
          message: 'handoff_session',
          errorCode: 'unsupported_message',
        ),
        isBackground: false,
      );
      final entry = update.entriesToAdd.single as ServerChatEntry;
      expect(
        (entry.message as ErrorMessage).errorCode,
        'bridge_update_required',
      );
    });
  });

  group('rememberedStartOptions', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('is the start message of the remembered settings', () async {
      await const SessionStartDefaultsStore().save(
        NewSessionParams(
          projectPath: '/workspace/last',
          provider: Provider.antigravity,
          permissionMode: PermissionMode.acceptEdits,
          antigravityModel: 'gemini-3.8-pro',
          antigravityThoughtLevel: 'high',
        ),
      );

      final start = await rememberedStartOptions(Provider.antigravity);

      expect(start, containsPair('type', 'start'));
      expect(start, containsPair('provider', 'antigravity'));
      expect(start, containsPair('model', 'gemini-3.8-pro'));
      expect(start, containsPair('effort', 'high'));
      expect(start, containsPair('permissionMode', 'acceptEdits'));

      final message = jsonDecode(
        ClientMessage.handoffSession(
          's1',
          target: Provider.antigravity,
          start: start,
        ).toJson(),
      );
      expect(message['start'], start);
    });

    test('is null when nothing is remembered for the agent', () async {
      await const SessionStartDefaultsStore().save(
        NewSessionParams(
          projectPath: '/workspace/last',
          provider: Provider.codex,
        ),
      );
      expect(await rememberedStartOptions(Provider.claude), isNull);
      expect(await rememberedStartOptions(Provider.codex), isNotNull);
    });
  });

  group('handoffTargets', () {
    const all = [
      NewSessionTab.codex,
      NewSessionTab.claude,
      NewSessionTab.antigravity,
    ];

    test('offers the other agents in sheet order', () {
      expect(
        handoffTargets(
          current: Provider.claude,
          supportsHandoff: true,
          visibleTabs: all,
        ),
        [Provider.codex, Provider.antigravity],
      );
      expect(
        handoffTargets(
          current: Provider.antigravity,
          supportsHandoff: true,
          visibleTabs: all,
        ),
        [Provider.codex, Provider.claude],
      );
    });

    test('leaves out agents that are switched off or unavailable', () {
      expect(
        handoffTargets(
          current: Provider.codex,
          supportsHandoff: true,
          visibleTabs: const [NewSessionTab.codex, NewSessionTab.claude],
        ),
        [Provider.claude],
      );
    });

    test(
      'offers a session of several folders only to agents that take them',
      () {
        List<Provider> targets({required bool spansFolders}) => handoffTargets(
          current: Provider.claude,
          supportsHandoff: true,
          visibleTabs: const [...all, NewSessionTab.copilot],
          takesExtraDirectories: spansFolders
              ? (provider) => provider != Provider.copilot
              : null,
        );
        expect(targets(spansFolders: false), contains(Provider.copilot));
        expect(targets(spansFolders: true), [
          Provider.codex,
          Provider.antigravity,
        ]);
      },
    );

    test('is empty for a Bridge without handoff', () {
      expect(
        handoffTargets(
          current: Provider.codex,
          supportsHandoff: false,
          visibleTabs: all,
        ),
        isEmpty,
      );
    });
  });

  group('HandoffMessage.parse', () {
    test('reads the first prompt of the continuing session', () {
      final handoff = HandoffMessage.parse(_prompt)!;
      expect(handoff.source, 'Claude Code');
      expect(handoff.target, 'Codex');
    });

    test('reads the note request', () {
      final handoff = HandoffMessage.parse(_noteRequest)!;
      expect(handoff.source, isNull);
      expect(handoff.target, 'Antigravity');
    });

    test('reads legacy ccpocket handoff markers from past sessions', () {
      final prompt = HandoffMessage.parse(_legacyPrompt)!;
      expect(prompt.source, 'Claude Code');
      expect(prompt.target, 'Codex');
      final note = HandoffMessage.parse(_legacyNoteRequest)!;
      expect(note.source, isNull);
      expect(note.target, 'Antigravity');
    });

    test('ignores ordinary messages', () {
      expect(HandoffMessage.parse('Please hand off to Codex'), isNull);
      expect(HandoffMessage.parse('See [sozoro handoff: A → B]'), isNull);
      expect(HandoffMessage.parse('[sozoro handoff something else'), isNull);
      expect(HandoffMessage.parse('See [ccpocket handoff: A → B]'), isNull);
      expect(HandoffMessage.parse('[ccpocket handoff something else'), isNull);
    });
  });

  group('UserBubble', () {
    testWidgets('shows a handoff prompt as a card that expands', (
      tester,
    ) async {
      await tester.pumpWidget(_wrap(const UserBubble(text: _prompt)));

      expect(find.text('Handed off from Claude Code'), findsOneWidget);
      expect(find.textContaining('Markup is done.'), findsNothing);

      await tester.tap(find.text('Handed off from Claude Code'));
      await tester.pump();
      expect(find.textContaining('Markup is done.'), findsOneWidget);
    });

    testWidgets('labels the note request with its target', (tester) async {
      await tester.pumpWidget(
        _wrap(const UserBubble(text: _noteRequest), locale: const Locale('ja')),
      );
      expect(find.text('Antigravityへの引き継ぎメモを依頼'), findsOneWidget);
    });

    testWidgets('keeps ordinary messages as they are', (tester) async {
      await tester.pumpWidget(_wrap(const UserBubble(text: 'hello')));
      expect(find.byKey(const ValueKey('handoff_bubble')), findsNothing);
      expect(find.text('hello', findRichText: true), findsOneWidget);
    });
  });

  test('the usage limit of a session ends at its reset time', () {
    SessionUsageLimit? limit(Object? json) => SessionInfo.fromJson({
      'id': 's1',
      'projectPath': '/p',
      'usageLimit': ?json,
    }).usageLimit;
    final now = DateTime.utc(2027, 1, 1, 12);
    expect(limit(null), isNull);
    expect(limit(<String, dynamic>{})!.isActive(now), isTrue);
    expect(limit({'resetAt': '2027-01-01T13:00:00Z'})!.isActive(now), isTrue);
    expect(limit({'resetAt': '2027-01-01T11:00:00Z'})!.isActive(now), isFalse);
  });

  group('showHandoffDialog', () {
    HandoffChoice? result;
    var closed = false;
    final confirm = find.byKey(const ValueKey('handoff_confirm_button'));
    final keep = find.byKey(const ValueKey('handoff_keep_source'));

    Future<void> open(
      WidgetTester tester, {
      List<Provider> targets = const [Provider.codex],
      bool canKeepSource = true,
      bool keepSource = false,
      bool hasQueuedMessage = false,
    }) async {
      result = null;
      closed = false;
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showHandoffDialog(
                  context,
                  source: Provider.claude,
                  targets: targets,
                  canKeepSource: canKeepSource,
                  keepSource: keepSource,
                  hasQueuedMessage: hasQueuedMessage,
                );
                closed = true;
              },
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('returns the only agent, the note and the instruction', (
      tester,
    ) async {
      await open(tester);
      expect(find.textContaining('waiting message'), findsNothing);
      await tester.enterText(
        find.byKey(const ValueKey('handoff_instruction_field')),
        'Only the tests',
      );
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(result, (
        target: Provider.codex,
        keepSource: false,
        instruction: 'Only the tests',
      ));
    });

    testWidgets('waits for a choice between several agents', (tester) async {
      await open(tester, targets: const [Provider.codex, Provider.antigravity]);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.tap(
        find.byKey(const ValueKey('handoff_target_antigravity')),
      );
      await tester.pump();
      await tester.tap(keep);
      await tester.pump();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(result, (
        target: Provider.antigravity,
        keepSource: true,
        instruction: '',
      ));
    });

    testWidgets('starts with the open session at the usage limit', (
      tester,
    ) async {
      await open(tester, keepSource: true, hasQueuedMessage: true);
      expect(find.textContaining('waiting message'), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(result!.keepSource, isTrue);
    });

    testWidgets('an older Bridge can only stop the session', (tester) async {
      await open(tester, canKeepSource: false, keepSource: true);
      expect(keep, findsNothing);
      expect(find.textContaining('This session then stops'), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(result!.keepSource, isFalse);
    });

    testWidgets('returns null when cancelled', (tester) async {
      await open(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(result, isNull);
    });
  });

  group('UsageLimitPanel', () {
    late _LimitBridge bridge;
    late SettingsCubit settings;

    Future<void> pump(WidgetTester tester, SessionUsageLimit? limit) async {
      SharedPreferences.setMockInitialValues({});
      bridge = _LimitBridge([
        SessionInfo(
          id: 's1',
          provider: 'claude',
          projectPath: '/p',
          status: 'idle',
          createdAt: '',
          lastActivityAt: '',
          usageLimit: limit,
        ),
      ]);
      addTearDown(bridge.dispose);
      settings = SettingsCubit(await SharedPreferences.getInstance());
      addTearDown(settings.close);
      final sessions = ActiveSessionsCubit(
        bridge.sessions,
        const Stream.empty(),
      );
      addTearDown(sessions.close);
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: settings),
              BlocProvider.value(value: sessions),
            ],
            child: _wrap(
              const UsageLimitPanel(sessionId: 's1', provider: Provider.claude),
            ),
          ),
        ),
      );
    }

    final panel = find.byKey(const ValueKey('usage_limit_panel'));

    testWidgets('hands over and leaves the session open', (tester) async {
      await pump(tester, const SessionUsageLimit());
      expect(find.text('Usage limit reached'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('usage_limit_handoff_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('handoff_target_codex')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('handoff_confirm_button')));
      await tester.pump(const Duration(seconds: 1));
      final sent = bridge.sent.single;
      expect(sent['targetProvider'], 'codex');
      expect(sent['keepSource'], isTrue);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('sends nothing that would stop the session when the Bridge '
        'went away', (tester) async {
      await pump(tester, const SessionUsageLimit());
      await tester.tap(
        find.byKey(const ValueKey('usage_limit_handoff_button')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('handoff_target_codex')));
      await tester.pump();
      bridge.keepSource = false;
      await tester.tap(find.byKey(const ValueKey('handoff_confirm_button')));
      await tester.pump(const Duration(seconds: 1));
      expect(bridge.sent, isEmpty);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('is hidden without a limit and after its reset', (
      tester,
    ) async {
      await pump(tester, null);
      expect(panel, findsNothing);
      await pump(
        tester,
        SessionUsageLimit(
          resetAt: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      );
      expect(panel, findsNothing);
    });
  });
}

class _LimitBridge extends BridgeService {
  _LimitBridge(this._sessions);

  final List<SessionInfo> _sessions;
  final sent = <Map<String, dynamic>>[];
  bool keepSource = true;

  @override
  List<SessionInfo> get sessions => _sessions;
  @override
  bool get supportsSessionHandoff => true;
  @override
  bool get supportsHandoffKeepSource => keepSource;
  @override
  void send(ClientMessage message) =>
      sent.add(jsonDecode(message.toJson()) as Map<String, dynamic>);
}
