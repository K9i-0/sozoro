import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/machine_manager_service.dart';
import 'package:ccpocket/services/prompt_history_service.dart';
import 'package:ccpocket/services/ssh_bridge_tunnel_service.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

class _MemorySecureStorage implements FlutterSecureStorage {
  final Map<String, String> values;

  _MemorySecureStorage([Map<String, String>? initial]) : values = {...?initial};

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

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

class _DummySshSocket extends Fake implements SSHForwardChannel {
  final _in = StreamController<Uint8List>.broadcast();
  final _out = StreamController<List<int>>.broadcast();
  final _done = Completer<void>();

  @override
  Stream<Uint8List> get stream => _in.stream;

  @override
  StreamSink<List<int>> get sink => _out.sink;

  @override
  Future<void> get done => _done.future;

  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
    await _in.close();
    await _out.close();
  }

  @override
  void destroy() {
    if (!_done.isCompleted) _done.complete();
    unawaited(_in.close());
    unawaited(_out.close());
  }
}

class _FakeJumpClient extends Fake implements SSHClient {
  bool _closed = false;
  int pingCalls = 0;
  int closeCalls = 0;
  int forwardCalls = 0;

  @override
  bool get isClosed => _closed;

  @override
  Future<void> ping() async {
    pingCalls++;
    if (_closed) throw StateError('closed');
  }

  @override
  Future<void> close() async {
    closeCalls++;
    _closed = true;
  }

  @override
  Future<SSHForwardChannel> forwardLocal(
    String remoteHost,
    int remotePort, {
    String? localHost,
    int? localPort,
  }) async {
    forwardCalls++;
    if (_closed) throw StateError('closed');
    return _DummySshSocket();
  }
}

class _NullDatabaseService extends Fake implements DatabaseService {
  @override
  Future<Database?> get database async => null;
}

class _OnlineMachineManagerService extends MachineManagerService {
  _OnlineMachineManagerService(super.prefs, super.secureStorage);

  @override
  List<MachineWithStatus> get machinesWithStatus => currentMachines
      .map((m) => MachineWithStatus(machine: m, status: MachineStatus.online))
      .toList();
}

class _FastSyncPromptHistoryService extends PromptHistoryService {
  _FastSyncPromptHistoryService(
    super.dbService, {
    super.sshBridgeTunnelService,
  });

  final syncedTargets = <PromptHistorySyncTarget>[];

  @override
  Future<String?> syncBridge(
    PromptHistorySyncTarget target, {
    bool force = false,
  }) async {
    syncedTargets.add(target);
    return target.bridgeId;
  }
}

void main() {
  group('SshBridgeTunnelService', () {
    // No SSH password is stored, so every start stops at credential
    // resolution and never opens a network connection.
    const machine = Machine(
      id: 'm1',
      host: 'bridge.internal',
      port: 8765,
      sshEnabled: true,
      sshUsername: 'user',
      sshJumpHost: 'jump.internal',
    );

    late SshBridgeTunnelService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      service = SshBridgeTunnelService(
        MachineManagerService(prefs, _MemorySecureStorage()),
      );
    });

    tearDown(() => service.closeAll());

    test('a caller with a password prompt is still asked when it joins a '
        'start that had no credentials', () async {
      // A health check starts the tunnel without any way to ask for the
      // password; a connect that overlaps it must still get its prompt.
      final healthCheck = service.buildHttpBaseUrl(machine);
      var prompts = 0;
      final connect = service.buildWsUrl(
        machine,
        promptForPassword: () async {
          prompts++;
          return null;
        },
      );

      await expectLater(healthCheck, throwsA(isA<SSHAuthAbortError>()));
      await expectLater(connect, throwsA(isA<SSHAuthAbortError>()));
      expect(prompts, 1);
    });

    test(
      'callers without credentials share the failure of one start',
      () async {
        final first = service.buildHttpBaseUrl(machine);
        final second = service.buildHttpBaseUrl(machine);

        await expectLater(first, throwsA(isA<SSHAuthAbortError>()));
        await expectLater(second, throwsA(isA<SSHAuthAbortError>()));
      },
    );

    test('creates SSHClient with keepAliveInterval disabled so only one foreground '
        'keepalive timer runs', () {
      expect(
        SshBridgeTunnelService.defaultHealthCheckInterval,
        const Duration(seconds: 45),
      );
      final socket = _DummySshSocket();
      final client = SshBridgeTunnelService.createClientForTesting(
        socket,
        username: 'user',
        authType: SshAuthType.password,
        password: 'secret',
      );
      addTearDown(() async {
        await client.close();
        await socket.close();
      });

      expect(client.keepAliveInterval, isNull);
    });

    test(
      'suspendAllForBackground cancels health timer, closes jump client, '
      'blocks background redials, and resumeFromBackground lazily redials',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final storage = _MemorySecureStorage({'machine_m1_ssh_pass': 'secret'});
        final manager = MachineManagerService(prefs, storage);

        final createdClients = <_FakeJumpClient>[];
        final tunnelService = SshBridgeTunnelService(
          manager,
          healthCheckInterval: const Duration(milliseconds: 50),
          connectJumpClient:
              ({
                required host,
                required port,
                required username,
                required authType,
                required password,
                required privateKey,
                required timeout,
                required debugLog,
              }) async {
                final client = _FakeJumpClient();
                createdClients.add(client);
                return client;
              },
        );
        addTearDown(tunnelService.closeAll);

        final wsUrl = await tunnelService.buildWsUrl(machine);
        final localPort = Uri.parse(wsUrl).port;
        expect(createdClients, hasLength(1));
        expect(tunnelService.hasTunnel('m1'), isTrue);
        expect(tunnelService.hasActiveHealthTimerForTesting('m1'), isTrue);
        expect(tunnelService.isJumpClosedForTesting('m1'), isFalse);

        // Suspend for background: cancels health timer & closes jump client,
        // while keeping the local port registered for resume.
        tunnelService.suspendAllForBackground();
        expect(tunnelService.isSuspendedForBackground, isTrue);
        expect(tunnelService.hasActiveHealthTimerForTesting('m1'), isFalse);
        expect(tunnelService.isJumpClosedForTesting('m1'), isTrue);
        expect(tunnelService.machineIdForLocalPort(localPort), 'm1');

        final pingsAtSuspend = createdClients.first.pingCalls;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(createdClients.first.pingCalls, pingsAtSuspend);

        // Connecting to the loopback port while suspended must NOT redial.
        final blockedSocket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          localPort,
        );
        await blockedSocket.drain<void>().timeout(const Duration(seconds: 2));
        expect(createdClients, hasLength(1));

        // Resume does not eagerly redial; next forwarded socket redials lazily
        // and restarts the foreground health check timer.
        tunnelService.resumeFromBackground();
        expect(tunnelService.isSuspendedForBackground, isFalse);
        expect(createdClients, hasLength(1));

        final resumedSocket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          localPort,
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(createdClients, hasLength(2));
        expect(createdClients.last.forwardCalls, 1);
        expect(tunnelService.hasActiveHealthTimerForTesting('m1'), isTrue);
        resumedSocket.destroy();
      },
    );

    test('PromptHistoryService.syncAll closes temporary secondary SSH tunnels '
        'after sync completes', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = _MemorySecureStorage({
        'machine_m1_ssh_pass': 'secret1',
        'machine_m2_ssh_pass': 'secret2',
      });
      final manager = _OnlineMachineManagerService(prefs, storage);
      await manager.addMachine(machine);
      const secondaryMachine = Machine(
        id: 'm2',
        host: 'bridge2.internal',
        port: 8765,
        sshEnabled: true,
        sshUsername: 'user',
        sshJumpHost: 'jump2.internal',
      );
      await manager.addMachine(secondaryMachine);

      final clientsByHost = <String, _FakeJumpClient>{};
      final tunnelService = SshBridgeTunnelService(
        manager,
        connectJumpClient:
            ({
              required host,
              required port,
              required username,
              required authType,
              required password,
              required privateKey,
              required timeout,
              required debugLog,
            }) async {
              final client = _FakeJumpClient();
              clientsByHost[host] = client;
              return client;
            },
      );
      addTearDown(tunnelService.closeAll);

      manager.configureBridgeTunnelResolvers(
        wsUrlResolver: tunnelService.buildWsUrl,
        httpBaseUrlResolver: tunnelService.buildHttpBaseUrl,
        machineIdForLocalPort: tunnelService.machineIdForLocalPort,
      );

      // Pre-open m1's tunnel (simulating active primary connection).
      await tunnelService.buildWsUrl(machine);
      expect(tunnelService.hasTunnel('m1'), isTrue);
      expect(tunnelService.hasTunnel('m2'), isFalse);

      final promptHistory = _FastSyncPromptHistoryService(
        _NullDatabaseService(),
        sshBridgeTunnelService: tunnelService,
      );
      addTearDown(promptHistory.dispose);

      await promptHistory.syncAll(machineManager: manager);

      // Pre-existing primary tunnel stays open; temporary secondary tunnel
      // opened for syncAll is closed cleanly.
      expect(promptHistory.syncedTargets, hasLength(2));
      expect(tunnelService.hasTunnel('m1'), isTrue);
      expect(tunnelService.hasTunnel('m2'), isFalse);
      expect(clientsByHost['jump2.internal']?.isClosed, isTrue);
    });
  });
}
