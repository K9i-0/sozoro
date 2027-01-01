import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:ccpocket/services/ssh_startup_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/ssh_host_key_fixtures.dart';

String _privateKey() {
  final inline = Platform.environment['CCPOCKET_SSH_PRIVATE_KEY'];
  if (inline != null && inline.isNotEmpty) {
    return inline.replaceAll(r'\n', '\n');
  }

  final file =
      Platform.environment['CCPOCKET_SSH_PRIVATE_KEY_FILE'] ??
      '../../tools/ssh-jump-smoke/generated/id_ed25519';
  return File(file).readAsStringSync();
}

void _printSshDebugOnFailure(String? message) {
  if (message != null) {
    printOnFailure(message);
  }
}

void main() {
  final enabled = Platform.environment['CCPOCKET_SSH_PRIVATE_KEY_SMOKE'] == '1';

  group(
    'SSH private key smoke',
    skip: enabled ? null : 'smoke env not set',
    () {
      test('connects to docker sshd with private key auth', () async {
        final host =
            Platform.environment['CCPOCKET_SSH_KEY_HOST'] ?? '127.0.0.1';
        final port = int.parse(
          Platform.environment['CCPOCKET_SSH_KEY_PORT'] ?? '22220',
        );
        final username =
            Platform.environment['CCPOCKET_SSH_USERNAME'] ?? 'ccpocket';
        final privateKey = _privateKey();
        final hostKeys = SshHostKeyVerifier(MemorySecureStorage());
        final gateway = DartSshConnectionGateway(
          connectionTimeout: const Duration(seconds: 5),
          hostKeys: hostKeys,
          debugLog: _printSshDebugOnFailure,
        );

        Future<SshConnectionHandle> connect() => gateway.connect(
          host: host,
          port: port,
          username: username,
          authType: SshAuthType.privateKey,
          privateKey: privateKey,
        );

        // No host key is saved yet, so the server is refused until its key
        // has been accepted.
        final accepted = <SshHostKeyUnknown>[];
        final connection = await acceptingNewSshHostKeys(
          hostKeys,
          connect,
          accepted: accepted,
        );
        expect(accepted.map((offer) => (offer.host, offer.port)), [
          (host, port),
        ]);

        try {
          final output = utf8.decode(
            await connection.client.run('echo "Private key successful"'),
          );
          expect(output, contains('Private key successful'));
        } finally {
          connection.close();
        }

        // With the key saved, connecting again needs no confirmation.
        (await connect()).close();

        // A server that presents another key than the saved one is refused.
        await expectHostKeyChangeRefused(hostKeys, accepted.single, connect);
      });

      test(
        'connects to target through jump host with inherited private key',
        () async {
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
          final privateKey = _privateKey();
          final hostKeys = SshHostKeyVerifier(MemorySecureStorage());
          final gateway = DartSshConnectionGateway(
            connectionTimeout: const Duration(seconds: 5),
            hostKeys: hostKeys,
            debugLog: _printSshDebugOnFailure,
          );

          Future<SshConnectionHandle> connectThroughJump() => gateway.connect(
            host: targetHost,
            port: targetPort,
            username: username,
            authType: SshAuthType.privateKey,
            privateKey: privateKey,
            jump: SshJumpConfig(
              host: jumpHost,
              port: jumpPort,
              username: username,
              authType: SshAuthType.privateKey,
              jumpPrivateKey: privateKey,
            ),
          );

          // The jump host is refused first and the target after it, each
          // under its own name.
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
              await connection.client.run('echo "Private key jump successful"'),
            );
            expect(output, contains('Private key jump successful'));
          } finally {
            connection.close();
          }

          // A target that presents another key than the saved one is
          // refused, also behind a jump host whose key is fine.
          await expectHostKeyChangeRefused(
            hostKeys,
            accepted.last,
            connectThroughJump,
          );
        },
      );
    },
  );
}
