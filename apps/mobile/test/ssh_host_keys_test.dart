import 'dart:typed_data';

import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/ssh_host_key_fixtures.dart';

void main() {
  group('SshHostKeyVerifier', () {
    late MemorySecureStorage storage;
    late SshHostKeyVerifier hostKeys;
    final serverKey = testEd25519HostKey(1);
    final otherKey = testEd25519HostKey(2);

    setUp(() {
      storage = MemorySecureStorage();
      hostKeys = SshHostKeyVerifier(storage);
    });

    Future<SshHostKeyUnknown> offerFrom(
      String host,
      int port,
      Uint8List key,
    ) async {
      final check = await hostKeys.checkFor(host, port);
      expect(presentHostKey(check, key), isFalse);
      return check.problem! as SshHostKeyUnknown;
    }

    test('refuses a key that is not saved and reports it as unknown', () async {
      final check = await hostKeys.checkFor('dev.example.com', 22);

      expect(presentHostKey(check, serverKey), isFalse);

      final problem = check.problem;
      expect(problem, isA<SshHostKeyUnknown>());
      problem as SshHostKeyUnknown;
      expect(problem.host, 'dev.example.com');
      expect(problem.port, 22);
      expect(problem.keyType, 'ssh-ed25519');
      expect(problem.fingerprint, testFingerprintOf(serverKey));
      expect(problem.hostKey, serverKey);
      // Seeing a key never saves it.
      expect(storage.values, isEmpty);
    });

    test('accepts the key after the user has trusted it', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));

      final check = await hostKeys.checkFor('dev.example.com', 22);
      expect(presentHostKey(check, serverKey), isTrue);
      expect(check.problem, isNull);
      expect(
        storage.values[SshHostKeyVerifier.storageKey],
        '${SSHKnownHosts.line('dev.example.com', serverKey)}\n',
      );
    });

    test('refuses another key for a saved host and reports it as '
        'changed', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));

      final check = await hostKeys.checkFor('dev.example.com', 22);
      expect(presentHostKey(check, otherKey), isFalse);

      final problem = check.problem;
      expect(problem, isA<SshHostKeyChanged>());
      problem as SshHostKeyChanged;
      expect(problem.fingerprint, testFingerprintOf(otherKey));
      expect(problem.savedFingerprints, [testFingerprintOf(serverKey)]);
    });

    test('a key of another type for a saved host is changed, '
        'not unknown', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));

      final check = await hostKeys.checkFor('dev.example.com', 22);
      expect(
        presentHostKey(
          check,
          testRsaHostKey(3),
          negotiatedType: 'rsa-sha2-512',
        ),
        isFalse,
      );
      expect(check.problem, isA<SshHostKeyChanged>());
      // The key's own type, not the negotiated signature algorithm.
      expect(check.problem!.keyType, 'ssh-rsa');
    });

    test('trust never replaces a saved key', () async {
      // Two connections see different keys before anything is saved, as
      // when an attacker answers one of them.
      final first = await offerFrom('dev.example.com', 22, serverKey);
      final second = await offerFrom('dev.example.com', 22, otherKey);
      await hostKeys.trust(first);
      final saved = storage.values[SshHostKeyVerifier.storageKey];

      await expectLater(hostKeys.trust(second), throwsStateError);

      expect(storage.values[SshHostKeyVerifier.storageKey], saved);
      final check = await hostKeys.checkFor('dev.example.com', 22);
      expect(presentHostKey(check, otherKey), isFalse);
      expect(check.problem, isA<SshHostKeyChanged>());
    });

    test('keeps the jump host and the target apart', () async {
      await hostKeys.trust(await offerFrom('jump.example.com', 22, serverKey));

      // The jump host's key says nothing about the target behind it.
      final target = await hostKeys.checkFor('dev.internal', 22);
      expect(presentHostKey(target, serverKey), isFalse);
      expect(target.problem, isA<SshHostKeyUnknown>());
      expect(target.problem!.host, 'dev.internal');

      final jump = await hostKeys.checkFor('jump.example.com', 22);
      expect(presentHostKey(jump, serverKey), isTrue);
    });

    test('keeps another port of the same host apart', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));

      final check = await hostKeys.checkFor('dev.example.com', 2222);
      expect(presentHostKey(check, otherKey), isFalse);
      expect(check.problem, isA<SshHostKeyUnknown>());
      expect(check.problem!.port, 2222);

      await hostKeys.trust(check.problem! as SshHostKeyUnknown);
      final again = await hostKeys.checkFor('dev.example.com', 2222);
      expect(presentHostKey(again, otherKey), isTrue);
      final port22 = await hostKeys.checkFor('dev.example.com', 22);
      expect(presentHostKey(port22, otherKey), isFalse);
      expect(port22.problem, isA<SshHostKeyChanged>());
    });

    test('names a host the same way however it is written', () async {
      await hostKeys.trust(await offerFrom('Dev.Example.com', 22, serverKey));
      await hostKeys.trust(await offerFrom('[fd00::1]', 2222, otherKey));

      final name = await hostKeys.checkFor(' dev.example.com ', 22);
      expect(presentHostKey(name, serverKey), isTrue);
      final address = await hostKeys.checkFor('fd00::1', 2222);
      expect(presentHostKey(address, otherKey), isTrue);
    });

    test('forget removes only that host, and the next key is unknown '
        'again', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));
      await hostKeys.trust(await offerFrom('jump.example.com', 22, otherKey));

      await hostKeys.forget('dev.example.com', 22);

      final forgotten = await hostKeys.checkFor('dev.example.com', 22);
      expect(presentHostKey(forgotten, otherKey), isFalse);
      expect(forgotten.problem, isA<SshHostKeyUnknown>());
      final kept = await hostKeys.checkFor('jump.example.com', 22);
      expect(presentHostKey(kept, otherKey), isTrue);
    });

    test('keeps both keys when two are trusted at the same time', () async {
      final jump = await offerFrom('jump.example.com', 22, serverKey);
      final target = await offerFrom('dev.internal', 22, otherKey);

      await Future.wait([hostKeys.trust(jump), hostKeys.trust(target)]);

      final jumpCheck = await hostKeys.checkFor('jump.example.com', 22);
      expect(presentHostKey(jumpCheck, serverKey), isTrue);
      final targetCheck = await hostKeys.checkFor('dev.internal', 22);
      expect(presentHostKey(targetCheck, otherKey), isTrue);
    });

    test('fails closed when the saved keys cannot be read', () async {
      await hostKeys.trust(await offerFrom('dev.example.com', 22, serverKey));
      storage.readError = StateError('keychain locked');

      await expectLater(
        hostKeys.checkFor('dev.example.com', 22),
        throwsStateError,
      );
    });

    test('asks the server for a key of the saved type first', () async {
      final unknown = await hostKeys.checkFor('dev.example.com', 22);
      expect(unknown.algorithms.hostkey, const SSHAlgorithms().hostkey);

      final rsaKey = testRsaHostKey(3);
      final check = await hostKeys.checkFor('dev.example.com', 22);
      expect(
        presentHostKey(check, rsaKey, negotiatedType: 'rsa-sha2-512'),
        isFalse,
      );
      await hostKeys.trust(check.problem! as SshHostKeyUnknown);

      final saved = await hostKeys.checkFor('dev.example.com', 22);
      expect(saved.algorithms.hostkey.take(2), [
        SSHHostkeyType.rsaSha512,
        SSHHostkeyType.rsaSha256,
      ]);
      expect(
        saved.algorithms.hostkey.toSet(),
        const SSHAlgorithms().hostkey.toSet(),
      );
    });
  });
}
