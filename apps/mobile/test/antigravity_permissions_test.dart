import 'dart:async';
import 'dart:convert';

import 'package:ccpocket/features/antigravity_permissions/antigravity_permissions_screen.dart';
import 'package:ccpocket/features/antigravity_permissions/state/antigravity_permissions_cubit.dart';
import 'package:ccpocket/features/antigravity_permissions/state/antigravity_permissions_state.dart';
import 'package:ccpocket/features/antigravity_permissions/widgets/add_rule_dialog.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestBridge extends BridgeService {
  final responses = StreamController<ServerMessage>.broadcast(sync: true);
  final connection = StreamController<BridgeConnectionState>.broadcast(
    sync: true,
  );
  final sent = <Map<String, dynamic>>[];
  bool connected = true;

  @override
  Stream<ServerMessage> get messages => responses.stream;

  @override
  Stream<BridgeConnectionState> get connectionStatus => connection.stream;

  @override
  bool get isConnected => connected;

  @override
  void send(ClientMessage message) =>
      sent.add(jsonDecode(message.toJson()) as Map<String, dynamic>);

  String get lastRequestId => sent.last['requestId'] as String;

  @override
  void dispose() {
    responses.close();
    connection.close();
    super.dispose();
  }
}

const _samplePermissions = AntigravityPermissionLists(
  allow: ['command(git status)', 'mcp(dart-mcp/*)'],
  ask: ['mcp(cloudflare/*)'],
  deny: ['command(flutter install)'],
);

final _sampleHistory = [
  const AntigravityApprovalHistoryItem(
    id: 'command:command(gh run list)',
    action: 'command',
    suggestedRule: 'command(gh run list)',
    candidateRules: ['command(gh run list)', 'command(gh run list --limit 10)'],
    toolName: 'Bash',
    targetSummary: 'gh run list --limit 10',
    lastRawTarget: 'gh run list --limit 10',
    count: 3,
    firstSeenAt: 1000,
    lastSeenAt: 3000,
    lastSessionId: 's-1',
    sessionIds: ['s-1'],
    alreadyAllowed: false,
  ),
  const AntigravityApprovalHistoryItem(
    id: 'mcp:mcp(cloudflare/deploy)',
    action: 'mcp',
    suggestedRule: 'mcp(cloudflare/deploy)',
    candidateRules: ['mcp(cloudflare/deploy)', 'mcp(cloudflare/*)'],
    toolName: 'mcp__cloudflare__deploy',
    targetSummary: 'cloudflare/deploy',
    lastRawTarget: 'cloudflare/deploy',
    count: 2,
    firstSeenAt: 500,
    lastSeenAt: 2000,
    lastSessionId: 's-2',
    sessionIds: ['s-2'],
    alreadyAllowed: false,
    blockedBy: AntigravityPermissionConflict(
      list: AntigravityPermissionListType.ask,
      rule: 'mcp(cloudflare/*)',
    ),
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _TestBridge bridge;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    bridge = _TestBridge();
  });
  tearDown(() => bridge.dispose());

  AntigravityPermissionsCubit createCubit({
    String? sessionId,
    Duration? timeout,
  }) {
    final c = AntigravityPermissionsCubit(
      bridge: bridge,
      sessionId: sessionId,
      timeout: timeout ?? AntigravityPermissionsCubit.requestTimeout,
    );
    addTearDown(c.close);
    return c;
  }

  test('parses antigravity_permissions payload and client factories', () {
    final parsed = ServerMessage.fromJson({
      'type': 'antigravity_permissions',
      'requestId': 'ag-perm-1',
      'configPath': '/Users/me/.gemini/config/config.json',
      'permissions': {
        'allow': ['command(git)'],
        'ask': ['mcp(cloudflare/*)'],
        'deny': ['command(rm -rf)'],
      },
      'history': [
        {
          'id': 'command:command(gh run list)',
          'action': 'command',
          'suggestedRule': 'command(gh run list)',
          'candidateRules': ['command(gh run list)'],
          'toolName': 'Bash',
          'targetSummary': 'gh run list',
          'lastRawTarget': 'gh run list',
          'count': 4,
          'firstSeenAt': 1,
          'lastSeenAt': 2,
          'sessionIds': ['s1'],
          'alreadyAllowed': false,
          'blockedBy': {'list': 'ask', 'rule': 'command(*)'},
        },
      ],
    }) as AntigravityPermissionsMessage;

    expect(parsed.requestId, 'ag-perm-1');
    expect(parsed.configPath, '/Users/me/.gemini/config/config.json');
    expect(parsed.permissions?.allow, ['command(git)']);
    expect(parsed.permissions?.ask, ['mcp(cloudflare/*)']);
    expect(parsed.permissions?.deny, ['command(rm -rf)']);
    expect(parsed.history, hasLength(1));
    expect(
      parsed.history!.single.blockedBy?.list,
      AntigravityPermissionListType.ask,
    );

    final updateJson = jsonDecode(
      ClientMessage.updateAntigravityPermission(
        requestId: 'r1',
        action: 'add',
        list: 'allow',
        rule: 'command(git push)',
        sessionId: 's1',
      ).toJson(),
    ) as Map<String, dynamic>;
    expect(updateJson, {
      'type': 'update_antigravity_permission',
      'requestId': 'r1',
      'action': 'add',
      'list': 'allow',
      'rule': 'command(git push)',
      'sessionId': 's1',
    });
  });

  group('AntigravityPermissionsCubit', () {
    test(
      'loads permissions matching requestId and ignores unrelated responses',
      () {
        final cubit = createCubit(sessionId: 's-1');
        expect(bridge.sent.single['type'], 'get_antigravity_permissions');
        expect(bridge.sent.single['sessionId'], 's-1');

        bridge.responses.add(
          const AntigravityPermissionsMessage(
            requestId: 'other',
            permissions: _samplePermissions,
          ),
        );
        expect(cubit.state.loading, isTrue);

        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            configPath: '/Users/me/.gemini/config/config.json',
            permissions: _samplePermissions,
            history: _sampleHistory,
          ),
        );
        expect(cubit.state.loading, isFalse);
        expect(cubit.state.permissions.allow, _samplePermissions.allow);
        expect(cubit.state.history, hasLength(2));
      },
    );

    test(
      'handles unsupported Bridge, disconnect, and inline mutation errors',
      () {
        var cubit = createCubit();
        bridge.responses.add(
          const ErrorMessage(
            message: 'get_antigravity_permissions',
            errorCode: 'unsupported_message',
          ),
        );
        expect(cubit.state.failure, AntigravityPermissionsFailure.unsupported);

        cubit = createCubit();
        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            permissions: _samplePermissions,
            history: _sampleHistory,
          ),
        );
        cubit.addRule(AntigravityPermissionListType.allow, 'bad rule');
        expect(bridge.sent.last['type'], 'update_antigravity_permission');
        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            error: 'Invalid rule format',
          ),
        );
        expect(cubit.state.failure, isNull);
        expect(cubit.state.actionError, 'Invalid rule format');
        expect(cubit.state.permissions.allow, _samplePermissions.allow);

        bridge.connected = false;
        bridge.connection.add(BridgeConnectionState.disconnected);
        expect(cubit.state.failure, isNull); // No in-flight request.
        cubit.load();
        expect(cubit.state.failure, AntigravityPermissionsFailure.disconnected);
      },
    );
  });

  group('AntigravityPermissionsScreen', () {
    Widget buildScreen(AntigravityPermissionsCubit cubit, {String? sessionId}) {
      return MaterialApp(
        theme: AppTheme.lightTheme,
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BlocProvider.value(
          value: cubit,
          child: AntigravityPermissionsScreen(sessionId: sessionId),
        ),
      );
    }

    testWidgets(
      'shows session-grouped history, allows quick add, customize, and saved rule removal',
      (tester) async {
        final cubit = createCubit(sessionId: 's-1');
        await tester.pumpWidget(buildScreen(cubit, sessionId: 's-1'));

        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            configPath: '/Users/me/.gemini/config/config.json',
            permissions: _samplePermissions,
            history: _sampleHistory,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('This session'), findsOneWidget);
        expect(find.text('All sessions'), findsOneWidget);
        expect(find.text('command(gh run list)'), findsOneWidget);
        expect(find.text('3x'), findsOneWidget);
        expect(
          find.text('Ask rule takes priority: mcp(cloudflare/*)'),
          findsOneWidget,
        );

        // Quick-allow button sends update_antigravity_permission.
        await tester.tap(
          find.byKey(
            const ValueKey(
              'antigravity_history_allow_button_command:command(gh run list)',
            ),
          ),
        );
        await tester.pump();
        expect(bridge.sent.last['type'], 'update_antigravity_permission');
        expect(bridge.sent.last['action'], 'add');
        expect(bridge.sent.last['list'], 'allow');
        expect(bridge.sent.last['rule'], 'command(gh run list)');

        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            permissions: const AntigravityPermissionLists(
              allow: [
                'command(git status)',
                'mcp(dart-mcp/*)',
                'command(gh run list)',
              ],
              ask: ['mcp(cloudflare/*)'],
              deny: ['command(flutter install)'],
            ),
            history: _sampleHistory,
          ),
        );
        await tester.pumpAndSettle();

        // Open customize dialog and pick the alternative candidate chip.
        await tester.tap(
          find.byKey(
            const ValueKey(
              'antigravity_history_customize_button_mcp:mcp(cloudflare/deploy)',
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            const ValueKey('antigravity_candidate_chip_mcp(cloudflare/*)'),
          ),
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('antigravity_rule_confirm_button')),
        );
        await tester.pump();
        expect(bridge.sent.last['rule'], 'mcp(cloudflare/*)');

        bridge.responses.add(
          AntigravityPermissionsMessage(
            requestId: bridge.lastRequestId,
            permissions: _samplePermissions,
            history: _sampleHistory,
          ),
        );
        await tester.pumpAndSettle();

        // Switch to Saved rules tab and remove a rule.
        await tester.tap(
          find.byKey(const ValueKey('antigravity_permissions_saved_tab')),
        );
        await tester.pumpAndSettle();
        expect(find.text('command(git status)'), findsOneWidget);

        await tester.tap(
          find.byKey(const ValueKey('antigravity_remove_rule_button_0')),
        );
        await tester.pump();
        expect(bridge.sent.last['type'], 'update_antigravity_permission');
        expect(bridge.sent.last['action'], 'remove');
        expect(bridge.sent.last['rule'], 'command(git status)');
      },
    );

    testWidgets(
      'wraps long candidate rules and rule input without clipping on narrow screens',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const shortCandidate = 'command(python3 studio/tools/upload_assets.py)';
        const longCandidate =
            'command(python3 studio/tools/upload_assets.py --env staging --bucket preview-assets)';

        AddAntigravityRuleResult? result;
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme,
            locale: const Locale('ja'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    result = await showAddAntigravityRuleDialog(
                      context,
                      initialRule: shortCandidate,
                      candidateRules: const [shortCandidate, longCandidate],
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        final longCandidateFinder = find.byKey(
          const ValueKey('antigravity_candidate_chip_$longCandidate'),
        );
        expect(longCandidateFinder, findsOneWidget);

        final candidateText = tester.widget<Text>(
          find.descendant(of: longCandidateFinder, matching: find.byType(Text)),
        );
        expect(candidateText.maxLines, isNull);
        expect(candidateText.overflow, isNull);
        expect(candidateText.softWrap, isTrue);

        // Long rule wraps onto multiple lines (taller than single-line height).
        expect(tester.getSize(longCandidateFinder).height, greaterThan(48));

        // Rule input also supports multi-line wrapping.
        final ruleField = tester.widget<TextField>(
          find.byKey(const ValueKey('antigravity_rule_input')),
        );
        expect(ruleField.minLines, greaterThanOrEqualTo(2));
        expect(ruleField.maxLines, greaterThan(1));

        await tester.tap(longCandidateFinder);
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('antigravity_rule_confirm_button')),
        );
        await tester.pumpAndSettle();

        expect(result?.rule, longCandidate);
        expect(result?.list, AntigravityPermissionListType.allow);
      },
    );
  });
}
