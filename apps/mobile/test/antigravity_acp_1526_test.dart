import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/chat_session/permission_transcript.dart';
import 'package:ccpocket/features/chat_session/state/chat_session_cubit.dart';
import 'package:ccpocket/features/chat_session/state/streaming_state_cubit.dart';
import 'package:ccpocket/features/claude_session/claude_session_screen.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/providers/bridge_cubits.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/draft_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:ccpocket/widgets/approval_bar.dart';
import 'package:ccpocket/widgets/auto_review_escalation_badge.dart';
import 'package:ccpocket/widgets/bubbles/permission_request_bubble.dart';
import 'package:ccpocket/widgets/session_card/approval_areas.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AntigravityTestBridge extends BridgeService {
  _AntigravityTestBridge({this.antigravityForkSupported = true});

  bool antigravityForkSupported;
  final bool claudeForkSupported = true;

  final _messageController = StreamController<ServerMessage>.broadcast();
  final _taggedController =
      StreamController<(ServerMessage, String?)>.broadcast();
  final _connectionController =
      StreamController<BridgeConnectionState>.broadcast();
  final _fileListController = StreamController<List<String>>.broadcast();
  final _sessionListController =
      StreamController<List<SessionInfo>>.broadcast();

  final sentMessages = <ClientMessage>[];
  final copiedExplorerPairs = <(String, String)>[];
  final requestedHistories = <String>[];

  void emitMessage(ServerMessage msg, {String? sessionId}) {
    _taggedController.add((msg, sessionId));
    _messageController.add(msg);
  }

  void emitSessions(List<SessionInfo> sessions) {
    _sessionListController.add(sessions);
  }

  @override
  bool get supportsAntigravity => true;

  @override
  bool get supportsAntigravityCatalog => true;

  @override
  bool get supportsAntigravityFork => antigravityForkSupported;

  @override
  bool get supportsClaudeFork => claudeForkSupported;

  @override
  bool get isConnected => true;

  @override
  String? get httpBaseUrl => 'http://localhost:8765';

  @override
  Stream<ServerMessage> get messages => _messageController.stream;

  @override
  Stream<ServerMessage> messagesForSession(String sessionId) =>
      _taggedController.stream
          .where((pair) => pair.$2 == null || pair.$2 == sessionId)
          .map((pair) => pair.$1);

  @override
  Stream<BridgeConnectionState> get connectionStatus =>
      _connectionController.stream;

  @override
  Stream<List<String>> get fileList => _fileListController.stream;

  @override
  Stream<List<SessionInfo>> get sessionList => _sessionListController.stream;

  @override
  void send(ClientMessage message) {
    sentMessages.add(message);
  }

  @override
  void copyExplorerHistory(String fromSessionId, String toSessionId) {
    copiedExplorerPairs.add((fromSessionId, toSessionId));
    super.copyExplorerHistory(fromSessionId, toSessionId);
  }

  @override
  void requestSessionContext(String sessionId) {}

  @override
  void requestSessionHistory(String sessionId) {
    requestedHistories.add(sessionId);
  }

  @override
  void retainSessionHistory(String sessionId) {}

  @override
  void releaseSessionHistory(String sessionId) {}

  @override
  void requestFileList(String projectPath) {}

  @override
  void requestSessionList() {}

  @override
  void refreshBranch(String sessionId) {}

  @override
  void dispose() {
    _messageController.close();
    _taggedController.close();
    _connectionController.close();
    _fileListController.close();
    _sessionListController.close();
    super.dispose();
  }
}

Future<Widget> _buildAntigravityScreen({
  required _AntigravityTestBridge bridge,
  String sessionId = 'agy-1',
  Locale locale = const Locale('en'),
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: locale,
    theme: AppTheme.darkTheme,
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
          BlocProvider<ConnectionCubit>(
            create: (_) => ConnectionCubit(
              BridgeConnectionState.connected,
              bridge.connectionStatus,
            ),
          ),
          BlocProvider<FileListCubit>(
            create: (_) => FileListCubit(const <String>[], bridge.fileList),
          ),
          BlocProvider<SettingsCubit>(create: (_) => SettingsCubit(prefs)),
        ],
        child: ClaudeSessionScreen(
          sessionId: sessionId,
          provider: Provider.antigravity,
          projectPath: '/tmp/project',
          initialPermissionMode: PermissionMode.defaultMode.value,
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Protocol parsing (agy 1.5.26)', () {
    test(
      'AntigravitySettings parses supportsFork and preserves via copyWith',
      () {
        final supported = AntigravitySettings.fromJsonOrNull({
          'model': 'gemini-3.8-flash-high',
          'supportsFork': true,
        });
        expect(supported?.supportsFork, isTrue);
        expect(supported?.copyWith(model: 'other').supportsFork, isTrue);
        expect(supported?.copyWith(supportsFork: false).supportsFork, isFalse);

        final unsupported = AntigravitySettings.fromJsonOrNull({
          'model': 'gemini-3.8-flash-high',
          'supportsFork': false,
        });
        expect(unsupported?.supportsFork, isFalse);

        final legacy = AntigravitySettings.fromJsonOrNull({
          'model': 'gemini-3.8-flash-high',
        });
        expect(legacy?.supportsFork, isNull);
      },
    );

    test('ClientMessage.forkSession omits targetUuid for tail fork', () {
      final tailJson = jsonDecode(
        ClientMessage.forkSession('s-agy').toJson(),
      ) as Map<String, dynamic>;
      expect(tailJson, {'type': 'fork', 'sessionId': 's-agy'});
      expect(tailJson.containsKey('targetUuid'), isFalse);

      final emptyTargetJson = jsonDecode(
        ClientMessage.forkSession('s-agy', '').toJson(),
      ) as Map<String, dynamic>;
      expect(emptyTargetJson, {'type': 'fork', 'sessionId': 's-agy'});

      final midJson = jsonDecode(
        ClientMessage.forkSession('s-claude', 'u-1').toJson(),
      ) as Map<String, dynamic>;
      expect(midJson, {
        'type': 'fork',
        'sessionId': 's-claude',
        'targetUuid': 'u-1',
      });
    });

    test('PermissionRequestMessage parses agy 1.5.25+ autoReview metadata', () {
      final msg = ServerMessage.fromJson({
        'type': 'permission_request',
        'toolUseId': 'tu-1',
        'toolName': 'Bash',
        'input': {'command': 'git status'},
        'autoReview': {
          'decision': 'escalated',
          'mode': 'accept-edits',
          'trigger': {'type': 'default_fallback'},
        },
      }) as PermissionRequestMessage;

      expect(msg.autoReview, isNotNull);
      expect(msg.autoReview!.isEscalated, isTrue);
      expect(msg.autoReview!.decision, 'escalated');
      expect(msg.autoReview!.mode, 'accept-edits');
      expect(msg.autoReview!.triggerType, 'default_fallback');
      expect(msg.autoReview!.effectiveReason, isNull);
    });

    test('PermissionRequestMessage preserves unknown autoReview fields and handles absence', () {
      final withDetails = ServerMessage.fromJson({
        'type': 'permission_request',
        'toolUseId': 'tu-2',
        'toolName': 'Bash',
        'input': {'command': 'curl https://example.com'},
        'autoReview': {
          'decision': 'escalated',
          'mode': 'auto',
          'reason': 'Top-level fallback reason',
          'trigger': {
            'type': 'policy_rule',
            'reason': 'Outbound network access requires confirmation',
            'rule': 'net-egress-ask',
          },
          'extraVendorField': 42,
        },
      }) as PermissionRequestMessage;

      expect(
        withDetails.autoReview!.effectiveReason,
        'Outbound network access requires confirmation',
      );
      expect(withDetails.autoReview!.triggerRule, 'net-egress-ask');
      expect(withDetails.autoReview!.raw['extraVendorField'], 42);

      final legacy = ServerMessage.fromJson({
        'type': 'permission_request',
        'toolUseId': 'tu-3',
        'toolName': 'Bash',
        'input': {'command': 'ls'},
      }) as PermissionRequestMessage;
      expect(legacy.autoReview, isNull);

      final emptyAutoReview = ServerMessage.fromJson({
        'type': 'permission_request',
        'toolUseId': 'tu-4',
        'toolName': 'Bash',
        'input': {'command': 'ls'},
        'autoReview': <String, dynamic>{},
      }) as PermissionRequestMessage;
      expect(emptyAutoReview.autoReview, isNull);
    });

    test(
      'SessionInfo.pendingPermission parses autoReview from session_list',
      () {
        final list = ServerMessage.fromJson({
          'type': 'session_list',
          'sessions': [
            {
              'id': 's-agy',
              'provider': 'antigravity',
              'status': 'waiting_approval',
              'projectPath': '/tmp/repo',
              'createdAt': '2026-12-08T00:00:00Z',
              'lastActivityAt': '2026-12-08T00:00:01Z',
              'antigravitySettings': {'supportsFork': true},
              'pendingPermission': {
                'toolUseId': 'tu-9',
                'toolName': 'Bash',
                'input': {'command': 'rm -rf build'},
                'autoReview': {
                  'decision': 'escalated',
                  'mode': 'accept-edits',
                  'trigger': {'type': 'default_fallback'},
                },
              },
            },
          ],
        }) as SessionListMessage;

        final session = list.sessions.single;
        expect(session.antigravitySettings?.supportsFork, isTrue);
        expect(session.pendingPermission?.autoReview?.isEscalated, isTrue);
        expect(session.pendingPermission?.autoReview?.mode, 'accept-edits');
        expect(
          session.pendingPermission?.autoReview?.triggerType,
          'default_fallback',
        );
      },
    );
  });

  group('ChatSessionCubit Antigravity tail-fork gating', () {
    test('enables tail-fork only for idle Antigravity with capability and CLI support', () async {
      final bridge = _AntigravityTestBridge(antigravityForkSupported: true);
      final streaming = StreamingStateCubit();
      final cubit = ChatSessionCubit(
        sessionId: 'agy-1',
        provider: Provider.antigravity,
        bridge: bridge,
        streamingCubit: streaming,
      );
      addTearDown(() async {
        await cubit.close();
        await streaming.close();
        bridge.dispose();
      });

      // Never exposes mid-conversation per-message fork for Antigravity.
      expect(cubit.supportsFork, isFalse);

      // Default status is starting -> not idle yet.
      expect(cubit.supportsTailFork, isTrue);
      expect(cubit.canTailFork, isFalse);

      // Become idle with supportsFork: true -> enabled.
      bridge.emitMessage(
        ServerMessage.fromJson({
          'type': 'system',
          'subtype': 'init',
          'sessionId': 'agy-1',
          'provider': 'antigravity',
          'antigravity': {
            'model': 'gemini-3.8-flash-high',
            'supportsFork': true,
          },
        }),
        sessionId: 'agy-1',
      );
      bridge.emitMessage(
        const StatusMessage(status: ProcessStatus.idle),
        sessionId: 'agy-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(cubit.supportsTailFork, isTrue);
      expect(cubit.canTailFork, isTrue);

      // Running -> idle guard blocks tail-fork.
      bridge.emitMessage(
        const StatusMessage(status: ProcessStatus.running),
        sessionId: 'agy-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.canTailFork, isFalse);

      // Idle with queued input -> still blocked until queue clears.
      bridge.emitSessions([
        const SessionInfo(
          id: 'agy-1',
          provider: 'antigravity',
          status: 'idle',
          projectPath: '/tmp/project',
          createdAt: '2026-12-08T00:00:00Z',
          lastActivityAt: '2026-12-08T00:00:00Z',
          antigravitySettings: AntigravitySettings(
            model: 'gemini-3.8-flash-high',
            supportsFork: true,
          ),
          queuedInput: QueuedInputItem(
            itemId: 'q-1',
            text: 'Next prompt',
            createdAt: '2026-12-08T00:00:01Z',
          ),
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.state.queuedInput, isNotNull);
      expect(cubit.canTailFork, isFalse);

      // Clear queued input -> enabled again.
      bridge.emitSessions([
        const SessionInfo(
          id: 'agy-1',
          provider: 'antigravity',
          status: 'idle',
          projectPath: '/tmp/project',
          createdAt: '2026-12-08T00:00:00Z',
          lastActivityAt: '2026-12-08T00:00:02Z',
          antigravitySettings: AntigravitySettings(
            model: 'gemini-3.8-flash-high',
            supportsFork: true,
          ),
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      expect(cubit.canTailFork, isTrue);

      // Back to idle, but agy reports supportsFork: false -> hidden.
      bridge.emitMessage(
        const StatusMessage(status: ProcessStatus.idle),
        sessionId: 'agy-1',
      );
      bridge.emitMessage(
        ServerMessage.fromJson({
          'type': 'system',
          'subtype': 'antigravity_settings',
          'sessionId': 'agy-1',
          'provider': 'antigravity',
          'antigravity': {
            'model': 'gemini-3.8-flash-high',
            'supportsFork': false,
          },
        }),
        sessionId: 'agy-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.supportsTailFork, isFalse);
      expect(cubit.canTailFork, isFalse);

      // Older Bridge without antigravity_fork_v1 -> disabled even if supportsFork: true.
      bridge.antigravityForkSupported = false;
      bridge.emitMessage(
        ServerMessage.fromJson({
          'type': 'system',
          'subtype': 'antigravity_settings',
          'sessionId': 'agy-1',
          'provider': 'antigravity',
          'antigravity': {
            'model': 'gemini-3.8-flash-high',
            'supportsFork': true,
          },
        }),
        sessionId: 'agy-1',
      );
      await Future<void>.delayed(Duration.zero);
      expect(cubit.supportsTailFork, isFalse);
      expect(cubit.canTailFork, isFalse);
    });

    test('Claude sessions never expose Antigravity tail-fork', () async {
      final bridge = _AntigravityTestBridge(antigravityForkSupported: true);
      final streaming = StreamingStateCubit();
      final cubit = ChatSessionCubit(
        sessionId: 'claude-1',
        provider: Provider.claude,
        bridge: bridge,
        streamingCubit: streaming,
      );
      addTearDown(() async {
        await cubit.close();
        await streaming.close();
        bridge.dispose();
      });

      bridge.emitMessage(
        const StatusMessage(status: ProcessStatus.idle),
        sessionId: 'claude-1',
      );
      await Future<void>.delayed(Duration.zero);

      expect(cubit.supportsFork, isTrue);
      expect(cubit.supportsTailFork, isFalse);
      expect(cubit.canTailFork, isFalse);
    });
  });

  group('ClaudeSessionScreen Antigravity tail-fork UI', () {
    testWidgets(
      'shows Fork session in overflow menu when idle, omits mid-turn fork buttons, confirms & sends tail fork, and switches on forked session_created',
      (tester) async {
        final bridge = _AntigravityTestBridge(antigravityForkSupported: true);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(await _buildAntigravityScreen(bridge: bridge));
        await tester.pump();

        bridge.emitMessage(
          ServerMessage.fromJson({
            'type': 'system',
            'subtype': 'init',
            'sessionId': 'agy-1',
            'provider': 'antigravity',
            'antigravity': {
              'model': 'gemini-3.8-flash-high',
              'supportsFork': true,
            },
          }),
          sessionId: 'agy-1',
        );
        bridge.emitMessage(
          const AssistantServerMessage(
            message: AssistantMessage(
              id: 'a1',
              role: 'assistant',
              model: 'gemini-3.8-flash-high',
              content: [TextContent(text: 'First reply')],
            ),
            messageUuid: 'a1-uuid',
          ),
          sessionId: 'agy-1',
        );
        bridge.emitMessage(
          const ResultMessage(subtype: 'success'),
          sessionId: 'agy-1',
        );
        bridge.emitMessage(
          const StatusMessage(status: ProcessStatus.idle),
          sessionId: 'agy-1',
        );
        await tester.pump();
        await tester.pump();

        // Mid-conversation fork icon must NOT appear on Antigravity messages.
        expect(find.byKey(const ValueKey('fork_button')), findsNothing);

        // Open overflow menu -> Fork session item is present.
        await tester.tap(find.byKey(const ValueKey('session_overflow_menu')));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('menu_fork_session')), findsOneWidget);
        expect(find.text('Fork session'), findsOneWidget);

        // Tap Fork session -> confirmation dialog opens.
        await tester.tap(find.byKey(const ValueKey('menu_fork_session')));
        await tester.pumpAndSettle();

        expect(find.text('Fork session?'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('fork_confirm_button')),
          findsOneWidget,
        );

        // Confirm -> sends tail-fork request without targetUuid.
        await tester.tap(find.byKey(const ValueKey('fork_confirm_button')));
        await tester.pumpAndSettle();

        final forkSent = bridge.sentMessages
            .map((m) => jsonDecode(m.toJson()) as Map<String, dynamic>)
            .where((m) => m['type'] == 'fork')
            .toList();
        expect(forkSent, hasLength(1));
        expect(forkSent.single, {'type': 'fork', 'sessionId': 'agy-1'});

        // Bridge responds with session_created(forked: true) -> switches cleanly.
        bridge.emitMessage(
          ServerMessage.fromJson({
            'type': 'system',
            'subtype': 'session_created',
            'sessionId': 'agy-2',
            'sourceSessionId': 'agy-1',
            'provider': 'antigravity',
            'projectPath': '/tmp/project',
            'permissionMode': 'acceptEdits',
            'forked': true,
            'antigravity': {
              'model': 'gemini-3.8-flash-high',
              'permissionMode': 'acceptEdits',
              'supportsFork': true,
            },
          }),
        );
        await tester.pump();
        await tester.pump();

        expect(bridge.copiedExplorerPairs, [('agy-1', 'agy-2')]);
        expect(bridge.requestedHistories, contains('agy-2'));

        // Forked session's cubit received msg.antigravity non-provisionally.
        final cubitContext = tester.element(find.byType(Scaffold).last);
        final forkedCubit = cubitContext.read<ChatSessionCubit>();
        expect(forkedCubit.sessionId, 'agy-2');
        expect(forkedCubit.antigravitySettingsProvisional, isFalse);
        expect(
          forkedCubit.state.antigravitySettings?.model,
          'gemini-3.8-flash-high',
        );
        expect(forkedCubit.state.antigravitySettings?.supportsFork, isTrue);
      },
    );

    testWidgets(
      'hides Fork session in overflow menu when running or unsupported',
      (tester) async {
        final bridge = _AntigravityTestBridge(antigravityForkSupported: true);
        addTearDown(bridge.dispose);

        await tester.pumpWidget(await _buildAntigravityScreen(bridge: bridge));
        await tester.pump();

        bridge.emitMessage(
          const StatusMessage(status: ProcessStatus.running),
          sessionId: 'agy-1',
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('session_overflow_menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('menu_fork_session')), findsNothing);

        // Close popup menu.
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();

        // Now idle, but Bridge lacks antigravity_fork_v1.
        bridge.antigravityForkSupported = false;
        bridge.emitMessage(
          const StatusMessage(status: ProcessStatus.idle),
          sessionId: 'agy-1',
        );
        await tester.pump();

        await tester.tap(find.byKey(const ValueKey('session_overflow_menu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('menu_fork_session')), findsNothing);
      },
    );
  });

  group('AutoReviewEscalationBadge & approval UI', () {
    late TextEditingController feedbackController;

    setUp(() {
      feedbackController = TextEditingController();
    });

    tearDown(() {
      feedbackController.dispose();
    });

    Widget buildApprovalBar({
      required PermissionRequestMessage permission,
      bool isPlanApproval = false,
      Locale locale = const Locale('en'),
    }) {
      return MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        theme: AppTheme.darkTheme,
        home: Scaffold(
          body: ApprovalBar(
            appColors: AppColors.dark(),
            pendingPermission: permission,
            isPlanApproval: isPlanApproval,
            planFeedbackController: feedbackController,
            onApprove: () {},
            onReject: () {},
            onApproveAlways: () {},
          ),
        ),
      );
    }

    test(
      'humanizeAutoReviewIdentifier formats snake, kebab, and camel case',
      () {
        expect(
          humanizeAutoReviewIdentifier('network_egress'),
          'Network egress',
        );
        expect(humanizeAutoReviewIdentifier('policy-check'), 'Policy check');
        expect(humanizeAutoReviewIdentifier('shellPipe'), 'Shell pipe');
        expect(humanizeAutoReviewIdentifier('   '), '');
      },
    );

    testWidgets(
      'ApprovalBar shows localized escalation badge in EN and JA for default_fallback',
      (tester) async {
        const perm = PermissionRequestMessage(
          toolUseId: 'tu-1',
          toolName: 'Bash',
          input: {'command': 'git push'},
          autoReview: PermissionAutoReview(
            decision: 'escalated',
            mode: 'accept-edits',
            triggerType: 'default_fallback',
          ),
        );

        await tester.pumpWidget(
          buildApprovalBar(permission: perm, locale: const Locale('en')),
        );
        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsOneWidget,
        );
        expect(
          find.textContaining('Auto Review (Accept Edits)'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Requires manual approval in this mode'),
          findsOneWidget,
        );

        await tester.pumpWidget(
          buildApprovalBar(permission: perm, locale: const Locale('ja')),
        );
        await tester.pump();
        expect(find.textContaining('自動レビュー (Accept Edits)'), findsOneWidget);
        expect(find.textContaining('このモードでは手動承認が必要です'), findsOneWidget);
      },
    );

    testWidgets(
      'ApprovalBar formats explicit trigger reason, rule, and unknown trigger types cleanly',
      (tester) async {
        const explicitPerm = PermissionRequestMessage(
          toolUseId: 'tu-2',
          toolName: 'Bash',
          input: {'command': 'curl https://example.com'},
          autoReview: PermissionAutoReview(
            decision: 'escalated',
            mode: 'auto',
            triggerType: 'policy_rule',
            triggerReason: 'External network request',
            triggerRule: 'allowlist-egress',
          ),
        );

        await tester.pumpWidget(buildApprovalBar(permission: explicitPerm));
        expect(find.textContaining('Auto Review (Auto)'), findsOneWidget);
        expect(
          find.textContaining(
            'External network request · Matched rule: allowlist-egress',
          ),
          findsOneWidget,
        );

        const unknownTriggerPerm = PermissionRequestMessage(
          toolUseId: 'tu-3',
          toolName: 'Bash',
          input: {'command': 'sudo echo hi'},
          autoReview: PermissionAutoReview(
            decision: 'escalated',
            mode: 'auto',
            triggerType: 'privilege_escalation_check',
          ),
        );

        await tester.pumpWidget(
          buildApprovalBar(permission: unknownTriggerPerm),
        );
        expect(
          find.textContaining('Privilege escalation check'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ApprovalBar omits badge for normal default-mode approvals, non-escalated decisions, and plan approvals',
      (tester) async {
        await tester.pumpWidget(
          buildApprovalBar(
            permission: const PermissionRequestMessage(
              toolUseId: 'tu-default',
              toolName: 'Bash',
              input: {'command': 'ls'},
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsNothing,
        );

        await tester.pumpWidget(
          buildApprovalBar(
            permission: const PermissionRequestMessage(
              toolUseId: 'tu-non-esc',
              toolName: 'Bash',
              input: {'command': 'ls'},
              autoReview: PermissionAutoReview(
                decision: 'approved',
                mode: 'auto',
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsNothing,
        );

        await tester.pumpWidget(
          buildApprovalBar(
            isPlanApproval: true,
            permission: const PermissionRequestMessage(
              toolUseId: 'tu-plan',
              toolName: 'ExitPlanMode',
              input: {'plan': 'Step 1'},
              autoReview: PermissionAutoReview(
                decision: 'escalated',
                mode: 'auto',
                triggerType: 'default_fallback',
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'SessionCardToolApprovalArea and PermissionRequestBubble render autoReview badge when escalated',
      (tester) async {
        const perm = PermissionRequestMessage(
          toolUseId: 'tu-card',
          toolName: 'Bash',
          input: {'command': 'npm publish'},
          autoReview: PermissionAutoReview(
            decision: 'escalated',
            mode: 'accept-edits',
            triggerType: 'default_fallback',
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: AppTheme.darkTheme,
            home: Scaffold(
              body: Column(
                children: [
                  SessionCardToolApprovalArea(
                    permission: perm,
                    statusColor: Colors.amber,
                    onApprove: () {},
                    onReject: () {},
                  ),
                  const PermissionRequestBubble(
                    message: perm,
                    status: PermissionTranscriptStatus.pending,
                  ),
                ],
              ),
            ),
          ),
        );

        // Session card shows badge immediately; transcript bubble shows on expand.
        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsOneWidget,
        );

        await tester.tap(find.byType(PermissionRequestBubble));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const ValueKey('auto_review_escalation_badge')),
          findsNWidgets(2),
        );
      },
    );
  });
}
