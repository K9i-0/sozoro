import 'package:ccpocket/features/bots/worker_review.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/models/messages.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> show(WidgetTester tester, Map<String, dynamic> details) async {
    final msg = ServerMessage.fromJson({
      'type': 'worker_review',
      'id': 'abc',
      'details': {'requester': 'Parent', ...details},
    }) as WorkerReviewMessage;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: WorkerReviewCard(details: msg.details!),
      ),
    );
  }

  testWidgets('shows full policy changes without a persistent decision', (
    tester,
  ) async {
    await show(tester, {
      'kind': 'policy',
      'scope': 'global',
      'before': {
        'rules': [
          {'text': 'old'},
        ],
      },
      'after': {
        'rules': [
          {'text': 'new'},
        ],
      },
      'persistent': true,
    });
    expect(find.textContaining('old'), findsOneWidget);
    expect(find.textContaining('new'), findsOneWidget);
    expect(find.text('Always allow this direction'), findsNothing);
    expect(find.text('Save'), findsOneWidget);
  });
  testWidgets('offers permanent approval only for registered pairs', (
    tester,
  ) async {
    for (final registered in [false, true]) {
      await show(tester, {
        'kind': 'launch',
        'source': {
          'projectId': 'A',
          'roots': ['/a'],
        },
        'target': {
          'projectId': 'B',
          'roots': ['/b'],
        },
        'provider': 'codex',
        'prompt': 'Review code',
        'persistent': registered,
      });
      expect(find.textContaining('/a'), findsOneWidget);
      expect(find.textContaining('/b'), findsOneWidget);
      expect(find.text('Allow once'), findsOneWidget);
      expect(find.text('Reject'), findsOneWidget);
      expect(
        find.text('Always allow this direction'),
        registered ? findsOneWidget : findsNothing,
      );
    }
  });
}
