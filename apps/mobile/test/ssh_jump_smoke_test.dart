import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:ccpocket/services/ssh_startup_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/ssh_host_key_fixtures.dart';

void _printSshDebugOnFailure(String? message) {
  if (message != null) {
    printOnFailure(message);
  }
}

void main() {
  final enabled = Platform.environment['CCPOCKET_SSH_JUMP_SMOKE'] == '1';

  group('SSH jump host smoke', skip: enabled ? null : 'smoke env not set', () {
    test('direct target connection fails but jump route succeeds', () async {
      final targetHost =
          Platform.environment['CCPOCKET_SSH_TARGET_HOST'] ?? 'target-sshd';
      final targetPort = int.parse(
        Platform.environment['CCPOCKET_SSH_TARGET_PORT'] ?? '22',
      );
      final jumpHost =
          Platform.environment['CCPOCKET_SSH_JUMP_HOST'] ?? '127.0.0.1';
      final jumpPort = int.parse(
        Platform.environment['CCPOCKET_SSH_JUMP_PORT'] ?? '22220',
      );
      final username =
          Platform.environment['CCPOCKET_SSH_USERNAME'] ?? 'ccpocket';
      final password =
          Platform.environment['CCPOCKET_SSH_PASSWORD'] ?? 'ccpocket';
      final hostKeys = SshHostKeyVerifier(MemorySecureStorage());
      final gateway = DartSshConnectionGateway(
        connectionTimeout: const Duration(seconds: 5),
        hostKeys: hostKeys,
        debugLog: _printSshDebugOnFailure,
      );

      await expectLater(
        gateway.connect(
          host: targetHost,
          port: targetPort,
          username: username,
          authType: SshAuthType.password,
          password: password,
        ),
        throwsA(anything),
      );

      Future<SshConnectionHandle> connectThroughJump() => gateway.connect(
        host: targetHost,
        port: targetPort,
        username: username,
        authType: SshAuthType.password,
        password: password,
        jump: SshJumpConfig(
          host: jumpHost,
          port: jumpPort,
          username: username,
          jumpPassword: password,
        ),
      );

      // No host key is saved yet: the jump host is refused first and the
      // target after it, each under its own name. The connection only goes
      // through once both keys have been accepted.
      final accepted = <SshHostKeyUnknown>[];
      final connection = await acceptingNewSshHostKeys(
        hostKeys,
        connectThroughJump,
        accepted: accepted,
      );
      expect(accepted.map((offer) => (offer.host, offer.port)), [
        (jumpHost, jumpPort),
        (targetHost, targetPort),
      ]);

      try {
        final output = utf8.decode(
          await connection.client.run('echo "Connection successful"'),
        );
        expect(output, contains('Connection successful'));
      } finally {
        connection.close();
      }

      // With both keys saved, connecting again needs no confirmation.
      (await connectThroughJump()).close();

      // A jump host that presents another key than the saved one is refused.
      await expectHostKeyChangeRefused(
        hostKeys,
        accepted.first,
        connectThroughJump,
      );
    });
  });
}
