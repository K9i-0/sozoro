import 'package:ccpocket/features/session_list/widgets/external_connection_dialog.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/connection_url_parser.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _replaceKeyButton = ValueKey('external_connect_replace_key_button');

Future<void> _pumpDialog(
  WidgetTester tester,
  Widget dialog, {
  Locale locale = const Locale('en'),
}) async {
  // The smallest phone the app runs on.
  await tester.binding.setSurfaceSize(const Size(320, 568));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: AppTheme.darkTheme,
      home: Scaffold(body: dialog),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('ExternalConnectionDialog', () {
    testWidgets('names host, port and transport of a new machine', (
      tester,
    ) async {
      await _pumpDialog(
        tester,
        const ExternalConnectionDialog(
          origin: ConnectionParamsOrigin.deepLink,
          host: 'fe80::1',
          port: 8765,
          useSsl: false,
          savesApiKey: true,
        ),
      );

      final l = AppLocalizations.of(
        tester.element(find.byType(ExternalConnectionDialog)),
      );
      expect(find.text('[fe80::1]:8765'), findsOneWidget);
      expect(find.text(l.externalConnectTransportPlain), findsOneWidget);
      expect(find.text(l.externalConnectFromLink), findsOneWidget);
      expect(find.text(l.externalConnectIncludesApiKey), findsOneWidget);
      expect(find.text(l.externalConnectConsequence), findsOneWidget);
      expect(find.byKey(_replaceKeyButton), findsNothing);
    });

    testWidgets('a scanned or copied link is not described as coming from '
        'outside the app', (tester) async {
      await _pumpDialog(
        tester,
        const ExternalConnectionDialog(
          origin: ConnectionParamsOrigin.qrCode,
          host: 'bridge.example.com',
          port: 443,
          useSsl: true,
          savesApiKey: false,
        ),
      );

      final l = AppLocalizations.of(
        tester.element(find.byType(ExternalConnectionDialog)),
      );
      expect(find.text('bridge.example.com:443'), findsOneWidget);
      expect(find.text(l.settingsBridgeTransportSecure), findsOneWidget);
      expect(find.text(l.externalConnectFromLink), findsNothing);
      expect(find.text(l.externalConnectIncludesApiKey), findsNothing);
    });

    testWidgets('shows no transport for an address without a scheme', (
      tester,
    ) async {
      await _pumpDialog(
        tester,
        const ExternalConnectionDialog(
          origin: ConnectionParamsOrigin.clipboard,
          host: 'studio.local',
          port: 8765,
          useSsl: null,
          savesApiKey: false,
        ),
      );

      expect(find.text('studio.local:8765'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('external_connect_transport')),
        findsNothing,
      );
    });

    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('says what a saved machine keeps and fits a small phone '
          '($locale)', (tester) async {
        // The longest variants: every notice, with and without the action
        // that replaces the key.
        for (final canReplaceApiKey in [false, true]) {
          await _pumpDialog(
            tester,
            ExternalConnectionDialog(
              origin: canReplaceApiKey
                  ? ConnectionParamsOrigin.clipboard
                  : ConnectionParamsOrigin.deepLink,
              host: 'bridge.example.com',
              port: 8765,
              useSsl: false,
              savesApiKey: false,
              savedMachineName: 'Office Mac',
              keepsSavedTransport: true,
              keepsSavedApiKey: true,
              canReplaceApiKey: canReplaceApiKey,
            ),
            locale: locale,
          );

          final l = AppLocalizations.of(
            tester.element(find.byType(ExternalConnectionDialog)),
          );
          expect(
            find.text(l.externalConnectSavedMachine('Office Mac')),
            findsOneWidget,
          );
          expect(
            find.text(l.externalConnectKeepsTransport('Office Mac')),
            findsOneWidget,
          );
          expect(
            find.text(l.externalConnectKeepsApiKey('Office Mac')),
            findsOneWidget,
          );
          // Only a link the user scanned or pasted in the app may replace
          // the key; a link opened from outside is told how to do that.
          expect(
            find.byKey(_replaceKeyButton),
            canReplaceApiKey ? findsOneWidget : findsNothing,
          );
          expect(
            find.text(l.externalConnectRepairHint),
            canReplaceApiKey ? findsNothing : findsOneWidget,
          );
          expect(tester.takeException(), isNull);
        }
      });

      testWidgets('the key replacement confirmation fits a small phone '
          '($locale)', (tester) async {
        await _pumpDialog(
          tester,
          const ReplaceSavedApiKeyDialog(machineName: 'Office Mac'),
          locale: locale,
        );

        final l = AppLocalizations.of(
          tester.element(find.byType(ReplaceSavedApiKeyDialog)),
        );
        expect(find.text(l.externalConnectReplaceKeyTitle), findsOneWidget);
        expect(
          find.text(l.externalConnectReplaceKeyBody('Office Mac')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
