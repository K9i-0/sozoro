import 'package:ccpocket/features/antigravity_permissions/antigravity_permissions_screen.dart';
import 'package:ccpocket/features/settings/state/settings_cubit.dart';
import 'package:ccpocket/features/settings/widgets/usage_section.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/mock/mock_scenarios.dart';
import 'package:ccpocket/screens/mock_preview_screen.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<SettingsCubit> createSettingsCubit() async {
    final prefs = await SharedPreferences.getInstance();
    final cubit = SettingsCubit(prefs);
    addTearDown(cubit.close);
    return cubit;
  }

  test('registers the three Antigravity mock preview scenarios', () {
    expect(mockScenarios, contains(antigravitySwarmScenario));
    expect(mockScenarios, contains(antigravityPermissionRulesScenario));
    expect(mockScenarios, contains(antigravityUsageScenario));
    expect(antigravitySwarmScenario.provider, MockScenarioProvider.antigravity);
    expect(
      antigravityPermissionRulesScenario.provider,
      MockScenarioProvider.antigravity,
    );
    expect(antigravityUsageScenario.provider, MockScenarioProvider.antigravity);
  });

  testWidgets(
    'Antigravity Permission Rules preview opens on saved rules and supports history tab',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme,
          locale: const Locale('ja'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  final route = buildMockScenarioRoute(
                    context,
                    antigravityPermissionRulesScenario,
                  );
                  if (route != null) Navigator.of(context).push(route);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(find.byType(AntigravityPermissionsScreen), findsOneWidget);
      expect(find.text('command(git status)'), findsOneWidget);
      expect(find.text('mcp(dart-mcp/*)'), findsOneWidget);
      expect(find.textContaining('(6)'), findsOneWidget);
      expect(find.textContaining('(2)'), findsWidgets);

      // Switch to approval history tab and verify mock entries render.
      await tester.tap(
        find.byKey(const ValueKey('antigravity_permissions_history_tab')),
      );
      await tester.pumpAndSettle();
      expect(find.text('command(gh pr view)'), findsOneWidget);
      expect(find.text('mcp(cloudflare/deploy)'), findsOneWidget);
    },
  );

  testWidgets('Antigravity Usage preview renders quota groups and bars', (
    tester,
  ) async {
    final settingsCubit = await createSettingsCubit();

    await tester.pumpWidget(
      BlocProvider.value(
        value: settingsCubit,
        child: MaterialApp(
          theme: AppTheme.darkTheme,
          locale: const Locale('ja'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  final route = buildMockScenarioRoute(
                    context,
                    antigravityUsageScenario,
                  );
                  if (route != null) Navigator.of(context).push(route);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();

    expect(find.byType(UsageSection), findsOneWidget);
    expect(find.text('Antigravity · Gemini'), findsOneWidget);
    expect(find.text('Antigravity · Claude · GPT'), findsOneWidget);
    expect(find.text('74%'), findsOneWidget);
    expect(find.text('26%'), findsOneWidget);
  });
}
