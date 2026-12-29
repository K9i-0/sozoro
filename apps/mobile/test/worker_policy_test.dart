import 'package:ccpocket/features/bots/worker_policy_client.dart';
import 'package:ccpocket/features/bots/worker_policy_models.dart';
import 'package:ccpocket/features/bots/worker_policy_section.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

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
  });
}
