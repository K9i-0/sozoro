import 'dart:convert';
import 'dart:typed_data';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/machine_manager_service.dart';
import 'package:ccpocket/services/ssh_host_keys.dart';
import 'package:ccpocket/services/ssh_startup_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/ssh_host_key_fixtures.dart';

class _FakeSecureStorage implements FlutterSecureStorage {
  final Map<String, String> values = {};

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
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return values[key];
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

class _ConnectionCall {
  final String host;
  final int port;
  final String username;
  final SshAuthType authType;
  final String? password;
  final String? privateKey;
  final SshJumpConfig? jump;

  const _ConnectionCall({
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    required this.password,
    required this.privateKey,
    required this.jump,
  });
}

class _RecordingConnectionGateway implements SshConnectionGateway {
  final calls = <_ConnectionCall>[];
  final clients = <_FakeRemoteClient>[];

  @override
  Future<SshConnectionHandle> connect({
    required String host,
    required int port,
    required String username,
    required SshAuthType authType,
    String? password,
    String? privateKey,
    SshJumpConfig? jump,
  }) async {
    calls.add(
      _ConnectionCall(
        host: host,
        port: port,
        username: username,
        authType: authType,
        password: password,
        privateKey: privateKey,
        jump: jump,
      ),
    );
    final client = _FakeRemoteClient();
    clients.add(client);
    return SshConnectionHandle(client);
  }
}

/// Stands in for the servers of a route. Like the real gateway, it checks
/// the jump host first and the target after it, each under its own name, and
/// only a server whose key passed gets credentials.
class _HostKeyCheckingGateway implements SshConnectionGateway {
  _HostKeyCheckingGateway(this.hostKeys, this.serverKeys);

  final SshHostKeyVerifier hostKeys;

  /// The key each server presents, by `host:port`.
  final Map<String, Uint8List> serverKeys;
  final credentialsSentTo = <String>[];

  @override
  Future<SshConnectionHandle> connect({
    required String host,
    required int port,
    required String username,
    required SshAuthType authType,
    String? password,
    String? privateKey,
    SshJumpConfig? jump,
  }) async {
    final route = [if (jump != null) (jump.host, jump.port), (host, port)];
    for (final (serverHost, serverPort) in route) {
      final check = await hostKeys.checkFor(serverHost, serverPort);
      final name = '$serverHost:$serverPort';
      if (!presentHostKey(check, serverKeys[name]!)) throw check.problem!;
      credentialsSentTo.add(name);
    }
    return SshConnectionHandle(_FakeRemoteClient());
  }
}

class _FakeRemoteClient implements SshRemoteClient {
  var closed = false;
  final commands = <String>[];

  @override
  Future<Uint8List> run(String command) async {
    commands.add(command);
    return utf8.encode('Connection successful');
  }

  @override
  Future<SshCommandResult> execute(String command) async {
    commands.add(command);
    return const SshCommandResult(exitCode: 0, output: 'ok');
  }

  @override
  void close() {
    closed = true;
  }
}

void main() {
  Future<MachineManagerService> createManager(
    Machine machine, {
    String? sshJumpPassword,
    String? sshJumpPrivateKey,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final manager = MachineManagerService(prefs, _FakeSecureStorage());
    await manager.addMachine(
      machine,
      sshPassword: machine.sshAuthType == SshAuthType.password ? 'pw' : null,
      sshPrivateKey: machine.sshAuthType == SshAuthType.privateKey
          ? 'private-key'
          : null,
      sshJumpPassword: sshJumpPassword,
      sshJumpPrivateKey: sshJumpPrivateKey,
    );
    return manager;
  }

  group('SshStartupService start preflight', () {
    test('checks npx before starting launchd service', () {
      final command = SshStartupService.startCommandForTest;

      expect(command, contains("/bin/zsh -li -c 'command -v npx"));
      expect(
        command,
        contains('npx is not available in the remote login shell'),
      );
      expect(command, contains('npx sozoro-bridge@1 setup'));
    });

    test('checks npx availability for the systemd service', () {
      final preflight = SshStartupService.startPreflightCommandForTest;

      expect(preflight, contains("grep -E '^ExecStart='"));
      expect(preflight, contains('/bin/bash -lc'));
      expect(
        preflight,
        contains(r'export PATH="$HOME/.local/bin:$HOME/bin:$PATH"'),
      );
      expect(preflight, contains(r'[ ! -x "$NPX_COMMAND" ]'));
      expect(preflight, contains('command -v npx'));
      expect(preflight, contains('exit 127'));
      expect(preflight, isNot(contains('bridge@latest setup')));
    });

    test('migrates persistent services away from @ccpocket/bridge and unbounded latest', () {
      final command = SshStartupService.startCommandForTest;

      expect(
        command,
        contains(
          r'if [ "$BRIDGE_COMMAND" != "exec npx --yes sozoro-bridge@1" ]',
        ),
      );
      expect(command, contains('(@ccpocket/bridge|sozoro-bridge)@(latest|1)'));
      expect(
        command,
        contains('Set :ProgramArguments:3 exec npx --yes sozoro-bridge@1'),
      );
      expect(
        command,
        contains(
          r's#(?:\@ccpocket/bridge\@(?:latest|1)|sozoro-bridge\@latest)#sozoro-bridge\@1#g',
        ),
      );
      expect(
        command,
        contains(
          r's#^(ExecStart=.*npx) (sozoro-bridge\@1(?:\x27|$))#$1 --yes $2#m',
        ),
      );
    });

    test('update preflight can fail before stop command runs', () {
      final command = SshStartupService.updateCommandForTest;
      final preflight = SshStartupService.startPreflightCommandForTest;
      final preflightIndex = command.indexOf('command -v npx');
      final stopIndex = command.indexOf('systemctl --user stop');

      expect(preflightIndex, isNonNegative);
      expect(stopIndex, isNonNegative);
      expect(preflightIndex, lessThan(stopIndex));
      expect(preflight, isNot(contains('bootout')));
      expect(preflight, isNot(contains('systemctl --user stop')));
    });
  });

  group('SshStartupService connection routing', () {
    test(
      'uses the direct SSH route when jump host is not configured',
      () async {
        final manager = await createManager(
          const Machine(
            id: 'm1',
            host: 'target.example.com',
            sshEnabled: true,
            sshUsername: 'target-user',
            sshPort: 2200,
          ),
        );
        final gateway = _RecordingConnectionGateway();
        final service = SshStartupService(manager, connectionGateway: gateway);

        final result = await service.testConnection('m1', password: 'pw');

        expect(result.success, isTrue);
        expect(gateway.calls, hasLength(1));
        expect(gateway.calls.single.host, 'target.example.com');
        expect(gateway.calls.single.port, 2200);
        expect(gateway.calls.single.username, 'target-user');
        expect(gateway.calls.single.password, 'pw');
        expect(gateway.calls.single.jump, isNull);
        expect(gateway.clients.single.closed, isTrue);
      },
    );

    test('passes jump host settings through the shared SSH route', () async {
      final manager = await createManager(
        const Machine(
          id: 'm2',
          host: 'target.internal',
          sshEnabled: true,
          sshUsername: 'target-user',
          sshPort: 22,
          sshJumpHost: 'jump.example.com',
          sshJumpPort: 2222,
          sshJumpUsername: 'jump-user',
        ),
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      final result = await service.testConnection('m2', password: 'pw');

      expect(result.success, isTrue);
      expect(gateway.calls, hasLength(1));
      final jump = gateway.calls.single.jump;
      expect(jump, isNotNull);
      expect(jump!.host, 'jump.example.com');
      expect(jump.port, 2222);
      expect(jump.username, 'jump-user');
      expect(jump.authType, SshAuthType.password);
      expect(jump.jumpPassword, 'pw');
      expect(gateway.clients.single.closed, isTrue);
    });

    test('passes separate jump host credentials when saved', () async {
      final manager = await createManager(
        const Machine(
          id: 'm5',
          host: 'target.internal',
          sshEnabled: true,
          sshUsername: 'target-user',
          sshJumpHost: 'jump.example.com',
          sshJumpUsername: 'jump-user',
          sshJumpAuthType: SshAuthType.password,
        ),
        sshJumpPassword: 'jump-pw',
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      final result = await service.testConnection('m5', password: 'target-pw');

      expect(result.success, isTrue);
      final jump = gateway.calls.single.jump;
      expect(jump, isNotNull);
      expect(jump!.authType, SshAuthType.password);
      expect(jump.jumpPassword, 'jump-pw');
    });

    test('start, stop, and update use the shared SSH route', () async {
      final manager = await createManager(
        const Machine(
          id: 'm3',
          host: 'target.internal',
          sshEnabled: true,
          sshUsername: 'target-user',
          sshJumpHost: 'jump.example.com',
          sshJumpUsername: 'jump-user',
        ),
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      expect(
        (await service.startBridgeServer('m3', password: 'pw')).success,
        isTrue,
      );
      expect(
        (await service.stopBridgeServer('m3', password: 'pw')).success,
        isTrue,
      );
      expect(
        (await service.updateBridgeServer('m3', password: 'pw')).success,
        isTrue,
      );

      expect(gateway.calls, hasLength(3));
      expect(gateway.calls.map((call) => call.jump?.host), [
        'jump.example.com',
        'jump.example.com',
        'jump.example.com',
      ]);
    });

    test('start, stop, and update use saved private key credentials', () async {
      final manager = await createManager(
        const Machine(
          id: 'm7',
          host: 'target.internal',
          sshEnabled: true,
          sshUsername: 'target-user',
          sshAuthType: SshAuthType.privateKey,
        ),
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      expect((await service.startBridgeServer('m7')).success, isTrue);
      expect((await service.stopBridgeServer('m7')).success, isTrue);
      expect((await service.updateBridgeServer('m7')).success, isTrue);

      expect(gateway.calls, hasLength(3));
      expect(
        gateway.calls.map((call) => call.authType),
        everyElement(SshAuthType.privateKey),
      );
      expect(gateway.calls.map((call) => call.password), everyElement(isNull));
      expect(
        gateway.calls.map((call) => call.privateKey),
        everyElement('private-key'),
      );
    });

    test(
      'passes target private key through jump host when credentials inherit',
      () async {
        final manager = await createManager(
          const Machine(
            id: 'm8',
            host: 'target.internal',
            sshEnabled: true,
            sshUsername: 'target-user',
            sshAuthType: SshAuthType.privateKey,
            sshJumpHost: 'jump.example.com',
            sshJumpUsername: 'jump-user',
          ),
        );
        final gateway = _RecordingConnectionGateway();
        final service = SshStartupService(manager, connectionGateway: gateway);

        final result = await service.startBridgeServer('m8');

        expect(result.success, isTrue);
        final jump = gateway.calls.single.jump;
        expect(jump, isNotNull);
        expect(jump!.authType, SshAuthType.privateKey);
        expect(jump.jumpPassword, isNull);
        expect(jump.jumpPrivateKey, 'private-key');
      },
    );

    test(
      'inline credential test fails before opening SSH when password missing',
      () async {
        final manager = await createManager(
          const Machine(
            id: 'm4',
            host: 'target.example.com',
            sshEnabled: true,
            sshUsername: 'target-user',
          ),
        );
        final gateway = _RecordingConnectionGateway();
        final service = SshStartupService(manager, connectionGateway: gateway);

        final result = await service.testConnectionWithCredentials(
          host: 'target.example.com',
          sshPort: 22,
          username: 'target-user',
          authType: SshAuthType.password,
        );

        expect(result.success, isFalse);
        expect(result.error, 'Password required');
        expect(gateway.calls, isEmpty);
      },
    );

    test('inline credential test passes separate jump password', () async {
      final manager = await createManager(
        const Machine(
          id: 'm6',
          host: 'target.example.com',
          sshEnabled: true,
          sshUsername: 'target-user',
        ),
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      final result = await service.testConnectionWithCredentials(
        host: 'target.example.com',
        sshPort: 22,
        username: 'target-user',
        authType: SshAuthType.password,
        password: 'target-pw',
        jumpHost: 'jump.example.com',
        jumpUsername: 'jump-user',
        jumpAuthType: SshAuthType.password,
        jumpPassword: 'jump-pw',
      );

      expect(result.success, isTrue);
      final jump = gateway.calls.single.jump;
      expect(jump, isNotNull);
      expect(jump!.username, 'jump-user');
      expect(jump.jumpPassword, 'jump-pw');
    });

    test('inline credential test passes separate jump private key', () async {
      final manager = await createManager(
        const Machine(
          id: 'm9',
          host: 'target.example.com',
          sshEnabled: true,
          sshUsername: 'target-user',
        ),
      );
      final gateway = _RecordingConnectionGateway();
      final service = SshStartupService(manager, connectionGateway: gateway);

      final result = await service.testConnectionWithCredentials(
        host: 'target.example.com',
        sshPort: 22,
        username: 'target-user',
        authType: SshAuthType.privateKey,
        privateKey: 'target-key',
        jumpHost: 'jump.example.com',
        jumpUsername: 'jump-user',
        jumpAuthType: SshAuthType.privateKey,
        jumpPrivateKey: 'jump-key',
      );

      expect(result.success, isTrue);
      final call = gateway.calls.single;
      expect(call.password, isNull);
      expect(call.privateKey, 'target-key');
      final jump = call.jump;
      expect(jump, isNotNull);
      expect(jump!.username, 'jump-user');
      expect(jump.authType, SshAuthType.privateKey);
      expect(jump.jumpPassword, isNull);
      expect(jump.jumpPrivateKey, 'jump-key');
    });
  });

  group('SshStartupService host keys', () {
    const machine = Machine(
      id: 'm1',
      host: 'target.internal',
      sshEnabled: true,
      sshUsername: 'target-user',
      sshJumpHost: 'jump.example.com',
      sshJumpPort: 2222,
    );
    final jumpKey = testEd25519HostKey(1);
    final targetKey = testEd25519HostKey(2);

    late _FakeSecureStorage storage;
    late MachineManagerService manager;
    late _HostKeyCheckingGateway gateway;
    late SshStartupService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storage = _FakeSecureStorage();
      manager = MachineManagerService(
        await SharedPreferences.getInstance(),
        storage,
      );
      await manager.addMachine(machine, sshPassword: 'pw');
      gateway = _HostKeyCheckingGateway(manager.sshHostKeys, {
        'jump.example.com:2222': jumpKey,
        'target.internal:22': targetKey,
      });
      service = SshStartupService(manager, connectionGateway: gateway);
    });

    String? savedHostKeys() => storage.values[SshHostKeyVerifier.storageKey];

    test('an unknown host key stops every SSH action before credentials are '
        'sent and is reported with its fingerprint', () async {
      final results = [
        await service.startBridgeServer('m1'),
        await service.stopBridgeServer('m1'),
        await service.updateBridgeServer('m1'),
        await service.testConnection('m1', password: 'pw'),
        await service.testConnectionWithCredentials(
          host: 'target.internal',
          sshPort: 22,
          username: 'target-user',
          authType: SshAuthType.password,
          password: 'pw',
          jumpHost: 'jump.example.com',
          jumpPort: 2222,
        ),
      ];

      for (final result in results) {
        expect(result.success, isFalse);
        final problem = result.hostKeyProblem;
        expect(problem, isA<SshHostKeyUnknown>());
        expect(problem!.host, 'jump.example.com');
        expect(problem.port, 2222);
        expect(problem.keyType, 'ssh-ed25519');
        expect(problem.fingerprint, testFingerprintOf(jumpKey));
        expect(result.error, isNot(contains('Authentication')));
      }
      expect(gateway.credentialsSentTo, isEmpty);
      // Running into a key never saves it.
      expect(savedHostKeys(), isNull);
    });

    test('the jump host and the target are confirmed one after the other, '
        'and then the action runs', () async {
      final first = await service.startBridgeServer('m1');
      expect(first.hostKeyProblem!.endpoint, 'jump.example.com:2222');
      await manager.sshHostKeys.trust(
        first.hostKeyProblem! as SshHostKeyUnknown,
      );

      // The jump host is trusted now; the target behind it is not.
      final second = await service.startBridgeServer('m1');
      expect(second.hostKeyProblem, isA<SshHostKeyUnknown>());
      expect(second.hostKeyProblem!.endpoint, 'target.internal:22');
      expect(second.hostKeyProblem!.fingerprint, testFingerprintOf(targetKey));
      expect(gateway.credentialsSentTo, ['jump.example.com:2222']);
      await manager.sshHostKeys.trust(
        second.hostKeyProblem! as SshHostKeyUnknown,
      );

      final third = await service.startBridgeServer('m1');
      expect(third.success, isTrue);
      expect(third.hostKeyProblem, isNull);
    });

    test('a changed host key is refused and cannot be trusted over the '
        'saved one', () async {
      await acceptingNewSshHostKeys(manager.sshHostKeys, () async {
        final result = await service.testConnection('m1', password: 'pw');
        if (result.hostKeyProblem case final problem?) throw problem;
        return result;
      });
      final saved = savedHostKeys();
      gateway.credentialsSentTo.clear();

      // Another server answers for the target.
      final attackerKey = testEd25519HostKey(9);
      gateway.serverKeys['target.internal:22'] = attackerKey;
      final result = await service.startBridgeServer('m1');

      final problem = result.hostKeyProblem;
      expect(problem, isA<SshHostKeyChanged>());
      problem as SshHostKeyChanged;
      expect(problem.endpoint, 'target.internal:22');
      expect(problem.fingerprint, testFingerprintOf(attackerKey));
      expect(problem.savedFingerprints, [testFingerprintOf(targetKey)]);
      expect(gateway.credentialsSentTo, ['jump.example.com:2222']);

      // Not even an explicit attempt to trust the new key replaces the old.
      await expectLater(
        manager.sshHostKeys.trust(
          SshHostKeyUnknown(
            host: problem.host,
            port: problem.port,
            keyType: problem.keyType,
            fingerprint: problem.fingerprint,
            hostKey: attackerKey,
          ),
        ),
        throwsStateError,
      );
      expect(savedHostKeys(), saved);
    });

    test('after the saved key is removed, the new key is asked about '
        'again', () async {
      await acceptingNewSshHostKeys(manager.sshHostKeys, () async {
        final result = await service.testConnection('m1', password: 'pw');
        if (result.hostKeyProblem case final problem?) throw problem;
        return result;
      });
      gateway.serverKeys['target.internal:22'] = testEd25519HostKey(9);

      await manager.sshHostKeys.forget('target.internal', 22);
      final result = await service.startBridgeServer('m1');

      expect(result.hostKeyProblem, isA<SshHostKeyUnknown>());
      expect(result.hostKeyProblem!.endpoint, 'target.internal:22');
    });
  });

  group('DartSshConnectionGateway host keys', () {
    test('every client it creates checks the server key against the saved '
        'ones', () async {
      final hostKeys = SshHostKeyVerifier(_FakeSecureStorage());
      final gateway = DartSshConnectionGateway(
        connectionTimeout: const Duration(seconds: 1),
        hostKeys: hostKeys,
      );
      final serverKey = testEd25519HostKey(1);

      for (final authType in SshAuthType.values) {
        final check = await hostKeys.checkFor('dev.example.com', 22);
        final socket = IdleSshSocket();
        final client = gateway.createClientForTesting(
          socket,
          username: 'user',
          authType: authType,
          password: 'pw',
          privateKey: testPrivateKeyPem(),
          hostKey: check,
        );
        addTearDown(client.close);

        final verify = client.onVerifyHostKeyBlob;
        expect(verify, isNotNull, reason: '$authType');
        expect(
          await verify!(
            'ssh-ed25519',
            utf8.encode(testFingerprintOf(serverKey)),
            serverKey,
          ),
          isFalse,
          reason: '$authType',
        );
        expect(check.problem, isA<SshHostKeyUnknown>(), reason: '$authType');
        expect(client.algorithms.hostkey, check.algorithms.hostkey);
        expect(client.disableHostkeyVerification, isFalse);
      }
    });
  });
}
