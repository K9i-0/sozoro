import 'package:ccpocket/features/local_bridge/data/local_bridge_models.dart';
import 'package:ccpocket/features/local_bridge/widgets/local_bridge_tools_card.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'local_bridge_fakes.dart';

void main() {
  testWidgets('opens and closes a missing optional tool with its command', (
    tester,
  ) async {
    final report = await FakeLocalBridge()
        .client(8765)
        .tools(apiKey: 'fixture-api-key');
    final LocalBridgeTool copilot = report.tools.singleWhere(
      (tool) => tool.id == 'copilot',
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: LocalBridgeToolTile(tool: copilot),
          ),
        ),
      ),
    );
    final command = find.text('npm install -g @github/copilot');
    expect(find.text('Optional · Not installed'), findsOneWidget);
    expect(command, findsNothing);

    // The tile saves that it is open before the command is built.
    for (final shown in [findsOneWidget, findsNothing, findsOneWidget]) {
      await tester.tap(find.text('GitHub Copilot'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(command, shown);
    }
    expect(find.textContaining('copilot login'), findsOneWidget);
  });
}
