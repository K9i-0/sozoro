import 'package:ccpocket/features/session_list/widgets/ssh_host_key_dialog.dart';
import 'package:ccpocket/l10n/app_localizations.dart';
import 'package:ccpocket/l10n/app_localizations_delegates.dart';
import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:ccpocket/theme/app_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/ssh_host_key_fixtures.dart';

SshHostKeyUnknown _unknown(String host, int port, int seed) {
  final key = testEd25519HostKey(seed);
  return SshHostKeyUnknown(
    host: host,
    port: port,
    keyType: 'ssh-ed25519',
    fingerprint: testFingerprintOf(key),
    hostKey: key,
  );
}

void main() {
  group('runWithSshHostKeyApproval', () {
    late List<SshHostKeyUnknown> trusted;
    late int runs;
    Object? outcome;

    setUp(() {
      trusted = [];
      runs = 0;
      outcome = null;
    });

    /// Shows a button that runs [action] through the approval flow and
    /// keeps what came out of it in [outcome].
    Future<void> pumpAction(
      WidgetTester tester,
      Future<String> Function() action, {
      Locale locale = const Locale('en'),
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.lightTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  try {
                    outcome = await runWithSshHostKeyApproval(
                      context,
                      trust: (offer) async => trusted.add(offer),
                      action: () {
                        runs++;
                        return action();
                      },
                    );
                  } catch (error) {
                    outcome = error;
                  }
                },
                child: const Text('run'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('run'));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the key type and fingerprint of a new host key, '
        'saves it when accepted and runs the action again', (tester) async {
      final offer = _unknown('dev.example.com', 22, 1);

      await pumpAction(
        tester,
        () async => trusted.isEmpty ? throw offer : 'connected',
      );

      expect(find.text('Verify this SSH server'), findsOneWidget);
      expect(find.textContaining('dev.example.com:22'), findsOneWidget);
      expect(find.text('ssh-ed25519'), findsOneWidget);
      expect(find.text(offer.fingerprint), findsOneWidget);
      expect(find.text(sshHostKeyFingerprintCommand), findsOneWidget);
      // Nothing is saved before the user has answered.
      expect(trusted, isEmpty);
      expect(runs, 1);

      await tester.tap(find.byKey(const ValueKey('ssh_host_key_trust_button')));
      await tester.pumpAndSettle();

      expect(trusted, [same(offer)]);
      expect(runs, 2);
      expect(outcome, 'connected');
      expect(find.byType(SshHostKeyUnknownDialog), findsNothing);
    });

    testWidgets('saves nothing and stops when the user cancels', (
      tester,
    ) async {
      final offer = _unknown('dev.example.com', 22, 1);

      await pumpAction(tester, () async => throw offer);
      await tester.tap(
        find.byKey(const ValueKey('ssh_host_key_cancel_button')),
      );
      await tester.pumpAndSettle();

      expect(trusted, isEmpty);
      expect(runs, 1);
      expect(outcome, same(offer));
    });

    testWidgets('saves nothing when the dialog is dismissed', (tester) async {
      final offer = _unknown('dev.example.com', 22, 1);

      await pumpAction(tester, () async => throw offer);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(trusted, isEmpty);
      expect(runs, 1);
      expect(outcome, same(offer));
    });

    testWidgets('asks for the jump host first and the target after it', (
      tester,
    ) async {
      final jump = _unknown('jump.example.com', 2222, 1);
      final target = _unknown('dev.internal', 22, 2);

      await pumpAction(tester, () async {
        if (!trusted.contains(jump)) throw jump;
        if (!trusted.contains(target)) throw target;
        return 'connected';
      });

      expect(find.textContaining('jump.example.com:2222'), findsOneWidget);
      expect(find.text(jump.fingerprint), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ssh_host_key_trust_button')));
      await tester.pumpAndSettle();

      // Accepting the jump host says nothing about the target.
      expect(trusted, [same(jump)]);
      expect(find.textContaining('dev.internal:22'), findsOneWidget);
      expect(find.text(target.fingerprint), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('ssh_host_key_trust_button')));
      await tester.pumpAndSettle();

      expect(trusted, [same(jump), same(target)]);
      expect(runs, 3);
      expect(outcome, 'connected');
    });

    testWidgets('shows a changed host key without any way to accept it', (
      tester,
    ) async {
      final saved = testFingerprintOf(testEd25519HostKey(1));
      final presented = testFingerprintOf(testEd25519HostKey(2));
      final changed = SshHostKeyChanged(
        host: 'dev.example.com',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: presented,
        savedFingerprints: [saved],
      );

      await pumpAction(tester, () async => throw changed);

      expect(find.text('SSH host key changed'), findsOneWidget);
      expect(find.textContaining('dev.example.com:22'), findsOneWidget);
      expect(find.text(saved), findsOneWidget);
      expect(find.text('ssh-ed25519 $presented'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('ssh_host_key_trust_button')),
        findsNothing,
      );
      // The only button closes the dialog.
      expect(
        find.descendant(
          of: find.byType(SshHostKeyChangedDialog),
          matching: find.bySubtype<ButtonStyleButton>(),
        ),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const ValueKey('ssh_host_key_changed_close_button')),
      );
      await tester.pumpAndSettle();

      expect(trusted, isEmpty);
      expect(runs, 1);
      expect(outcome, same(changed));
    });

    testWidgets('a host key that changes after being accepted is not asked '
        'about again', (tester) async {
      final offer = _unknown('dev.example.com', 22, 1);
      final changed = SshHostKeyChanged(
        host: 'dev.example.com',
        port: 22,
        keyType: 'ssh-ed25519',
        fingerprint: testFingerprintOf(testEd25519HostKey(2)),
        savedFingerprints: [offer.fingerprint],
      );

      await pumpAction(
        tester,
        () async => trusted.isEmpty ? throw offer : throw changed,
      );
      await tester.tap(find.byKey(const ValueKey('ssh_host_key_trust_button')));
      await tester.pumpAndSettle();

      expect(find.byType(SshHostKeyChangedDialog), findsOneWidget);
      expect(
        find.byKey(const ValueKey('ssh_host_key_trust_button')),
        findsNothing,
      );
      expect(trusted, [same(offer)]);
    });

    testWidgets('is localized', (tester) async {
      final offer = _unknown('dev.example.com', 22, 1);

      await pumpAction(
        tester,
        () async => throw offer,
        locale: const Locale('ja'),
      );

      expect(find.text('SSH サーバーの確認'), findsOneWidget);
      expect(find.text('信頼して続ける'), findsOneWidget);
      expect(find.text(offer.fingerprint), findsOneWidget);
    });
  });
}
