import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

/// Secure storage kept in memory, like the one the SSH credentials use.
class MemorySecureStorage implements FlutterSecureStorage {
  MemorySecureStorage([Map<String, String>? initial]) : values = {...?initial};

  final Map<String, String> values;

  /// When set, reading fails with it, as a locked keychain would.
  Object? readError;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    final error = readError;
    if (error != null) throw error;
    return values[key];
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    values.remove(key);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A connection on which the server never says anything.
class IdleSshSocket implements SSHSocket {
  final _incoming = StreamController<Uint8List>();
  final _outgoing = StreamController<List<int>>()..stream.drain<void>();
  final _done = Completer<void>();

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async => destroy();

  @override
  void destroy() {
    if (!_done.isCompleted) _done.complete();
    unawaited(_incoming.close());
    unawaited(_outgoing.close());
  }
}

/// A private key in the format the app stores, made of fixed bytes: it only
/// has to parse.
String testPrivateKeyPem() =>
    OpenSSHEd25519KeyPair(Uint8List(32), Uint8List(64), 'test').toPem();

/// An `ssh-ed25519` host key in SSH wire format. Each [seed] gives another
/// key.
Uint8List testEd25519HostKey(int seed) =>
    _hostKeyBlob('ssh-ed25519', [List.filled(32, seed)]);

/// An `ssh-rsa` host key in SSH wire format. Each [seed] gives another key.
Uint8List testRsaHostKey(int seed) => _hostKeyBlob('ssh-rsa', [
  [1, 0, 1],
  List.filled(257, seed),
]);

Uint8List _hostKeyBlob(String type, List<List<int>> fields) {
  final blob = BytesBuilder();
  for (final field in [utf8.encode(type), ...fields]) {
    blob.add((ByteData(4)..setUint32(0, field.length)).buffer.asUint8List());
    blob.add(field);
  }
  return blob.takeBytes();
}

/// `SHA256:…` of [hostKey], as `ssh-keygen -l` prints it.
String testFingerprintOf(Uint8List hostKey) {
  final digest = base64.encode(sha256.convert(hostKey).bytes);
  return 'SHA256:${digest.replaceAll('=', '')}';
}

/// What the SSH library calls the host key callback with for [hostKey].
bool presentHostKey(
  SshHostKeyCheck check,
  Uint8List hostKey, {
  String negotiatedType = 'ssh-ed25519',
}) => check.verify(
  negotiatedType,
  Uint8List.fromList(utf8.encode(testFingerprintOf(hostKey))),
  hostKey,
);

/// Runs [connect] the way a user who accepts every new SSH host key would:
/// each key that is not saved yet is saved, and [connect] runs again. The
/// accepted keys are added to [accepted] in the order they were offered.
Future<T> acceptingNewSshHostKeys<T>(
  SshHostKeyVerifier hostKeys,
  Future<T> Function() connect, {
  List<SshHostKeyUnknown>? accepted,
}) async {
  // A route has two servers at most: the jump host and the target.
  for (var attempt = 0; ; attempt++) {
    try {
      return await connect();
    } on SshHostKeyUnknown catch (offer) {
      if (attempt >= 2) rethrow;
      accepted?.add(offer);
      await hostKeys.trust(offer);
    }
  }
}

/// Makes the key saved for the server of [accepted] differ from the one the
/// server has, as after the server's identity changed.
Future<void> replaceSavedSshHostKey(
  SshHostKeyVerifier hostKeys,
  SshHostKeyUnknown accepted,
) async {
  final otherKey = testEd25519HostKey(0x5a);
  await hostKeys.forget(accepted.host, accepted.port);
  await hostKeys.trust(
    SshHostKeyUnknown(
      host: accepted.host,
      port: accepted.port,
      keyType: 'ssh-ed25519',
      fingerprint: testFingerprintOf(otherKey),
      hostKey: otherKey,
    ),
  );
}

/// Expects [connect] to be refused with [SshHostKeyChanged] for the server
/// of [accepted] once another key is saved for it, and to be offered no way
/// around it: connecting again is refused in the same way.
Future<void> expectHostKeyChangeRefused(
  SshHostKeyVerifier hostKeys,
  SshHostKeyUnknown accepted,
  Future<Object?> Function() connect,
) async {
  await replaceSavedSshHostKey(hostKeys, accepted);
  for (var attempt = 0; attempt < 2; attempt++) {
    await expectLater(
      connect(),
      throwsA(
        isA<SshHostKeyChanged>()
            .having((problem) => problem.host, 'host', accepted.host)
            .having((problem) => problem.port, 'port', accepted.port)
            .having(
              (problem) => problem.fingerprint,
              'presented fingerprint',
              accepted.fingerprint,
            ),
      ),
    );
  }
}
