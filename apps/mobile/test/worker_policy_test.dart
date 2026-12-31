import 'package:ccpocket/features/bots/worker_policy_client.dart';
import 'package:ccpocket/features/bots/worker_policy_models.dart';
import 'package:ccpocket/features/bots/worker_policy_section.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeWorkerPolicyClient implements WorkerPolicyClient {
  _FakeWorkerPolicyClient(this.snapshot);

  WorkerPolicySnapshot snapshot;
  WorkerPolicyScope? lastSaved;
  String? lastScope;
  String? lastScopeKey;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<WorkerPolicySnapshot> fetch() async => snapshot;

  @override
  Future<WorkerPolicySnapshot> save({
    required int version,
    required String scope,
    String? scopeKey,
    required WorkerPolicyScope value,
  }) async {
    lastScope = scope;
    lastScopeKey = scopeKey;
    lastSaved = value;
    snapshot = WorkerPolicySnapshot(
      version: version + 1,
      global: scope == 'global' ? value : snapshot.global,
      projects: snapshot.projects,
      bots: snapshot.bots,
    );
    return snapshot;
  }
}

class _CopilotBridge extends BridgeService {
  _CopilotBridge({required this.sozoroTools});

  final bool sozoroTools;

  @override
  bool providerSupports(Provider provider, ProviderFeature feature) =>
      sozoroTools;
}

void main() {
  group('WorkerPolicyModels', () {
    test('parses snapshot and scopes cleanly', () {
      final snap = WorkerPolicySnapshot.fromJson({
        'version': 3,
        'global': {
          'disabledProviders': ['antigravity'],
          'autonomy': 'proactive',
          'rules': [
            {'id': 'r1', 'text': 'Use Claude for 3D', 'updatedAt': 100},
          ],
        },
        'projects': {
          'proj-1': {
            'disabledProviders': [],
            'autonomy': 'on_request',
            'rules': [],
          },
        },
        'bots': {},
      });

      expect(snap.version, 3);
      expect(snap.global.disabledProviders, [Provider.antigravity]);
      expect(snap.global.autonomy, WorkerAutonomy.proactive);
      expect(snap.global.rules.single.text, 'Use Claude for 3D');
      expect(
        snap.scopeFor('project', 'proj-1').autonomy,
        WorkerAutonomy.onRequest,
      );
      expect(snap.scopeFor('bot', 'missing').isEmpty, isTrue);
    });
  });

  group('WorkerPolicyEditorSheet', () {
    late _FakeWorkerPolicyClient client;

    testWidgets('uses the language of the app', (tester) async {
      final japanese = RegExp(r'[\u3040-\u30ff\u4e00-\u9fff]');
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WorkerPolicyEditorSheet(
            scope: 'global',
            title: 'Global worker policy',
            client: _FakeWorkerPolicyClient(
              const WorkerPolicySnapshot(
                version: 1,
                global: WorkerPolicyScope(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tools not used for workers'), findsOneWidget);
      expect(find.textContaining(japanese), findsNothing);

      await tester.tap(find.byKey(const ValueKey('worker_policy_add_rule')));
      await tester.pumpAndSettle();
      expect(find.text('Add rule'), findsOneWidget);
      expect(find.textContaining(japanese), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('loads, edits, and saves global policy', (tester) async {
      final client = _FakeWorkerPolicyClient(
        const WorkerPolicySnapshot(
          version: 1,
          global: WorkerPolicyScope(
            disabledProviders: [Provider.antigravity],
            autonomy: WorkerAutonomy.defaultMode,
            rules: [WorkerPolicyRule(id: 'r1', text: 'Codex low effort')],
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: WorkerPolicyEditorSheet(
            scope: 'global',
            title: 'ワーカーポリシー（全体）',
            client: client,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Codex low effort'), findsOneWidget);

      // Toggle Codex disabled
      await tester.tap(
        find.byKey(const ValueKey('worker_policy_disable_codex')),
      );
      await tester.pumpAndSettle();

      // Add a new rule
      await tester.tap(find.byKey(const ValueKey('worker_policy_add_rule')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('worker_policy_rule_input')),
        '3Dの仕上げはClaude',
      );
      await tester.tap(find.byKey(const ValueKey('worker_policy_rule_save')));
      await tester.pumpAndSettle();

      expect(find.text('3Dの仕上げはClaude'), findsOneWidget);

      // Save
      await tester.tap(find.byKey(const ValueKey('worker_policy_save')));
      await tester.pumpAndSettle();

      expect(client.lastScope, 'global');
      expect(client.lastSaved?.disabledProviders, [
        Provider.antigravity,
        Provider.codex,
      ]);
      expect(client.lastSaved?.rules.map((r) => r.text).toList(), [
        'Codex low effort',
        '3Dの仕上げはClaude',
      ]);
    });

    Future<void> pumpWithCopilot(
      WidgetTester tester, {
      required bool enabled,
      bool sozoroTools = true,
      List<Provider> disabled = const [],
    }) async {
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsCubit(await SharedPreferences.getInstance())
        ..setAgentEnabled(Provider.copilot, enabled);
      addTearDown(settings.close);
      final bridge = _CopilotBridge(sozoroTools: sozoroTools);
      addTearDown(bridge.dispose);
      await tester.pumpWidget(
        RepositoryProvider<BridgeService>.value(
          value: bridge,
          child: BlocProvider<SettingsCubit>.value(
            value: settings,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: WorkerPolicyEditorSheet(
                scope: 'global',
                title: 'policy',
                client: client = _FakeWorkerPolicyClient(
                  WorkerPolicySnapshot(
                    version: 1,
                    global: WorkerPolicyScope(disabledProviders: disabled),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final copilot = find.byKey(const ValueKey('worker_policy_disable_copilot'));

    testWidgets('can block Copilot', (tester) async {
      await pumpWithCopilot(tester, enabled: true);
      await tester.tap(copilot);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('worker_policy_save')));
      await tester.pumpAndSettle();
      expect(client.lastSaved?.disabledProviders, [Provider.copilot]);
    });

    testWidgets('leaves Copilot out where it cannot be a worker', (
      tester,
    ) async {
      await pumpWithCopilot(tester, enabled: false);
      expect(copilot, findsNothing);
      await pumpWithCopilot(tester, enabled: true, sozoroTools: false);
      expect(copilot, findsNothing);
    });

    testWidgets('shows a blocked Copilot also where it cannot be a worker', (
      tester,
    ) async {
      await pumpWithCopilot(
        tester,
        enabled: false,
        sozoroTools: false,
        disabled: WorkerPolicyScope.fromJson({
          'disabledProviders': ['copilot'],
        }).disabledProviders,
      );
      expect(tester.widget<FilterChip>(copilot).selected, isTrue);
    });
  });
}
