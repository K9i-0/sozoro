import 'dart:async';

import 'package:ccpocket/models/machine.dart';
import 'package:ccpocket/services/bridge_endpoint_probe.dart';
import 'package:ccpocket/services/machine_manager_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('automatic mode detects a standard Bridge and stores WS', () async {
    final prefs = await SharedPreferences.getInstance();
    final probe = _StaticProbe(
      const BridgeEndpointProbeResult.reachable(BridgeTransport.standard, {
        'status': 'ok',
      }),
    );
    final manager = MachineManagerService(
      prefs,
      const FlutterSecureStorage(),
      endpointProbe: probe,
    );
    addTearDown(manager.dispose);

    await manager.addMachine(
      Machine(id: 'automatic', host: '127.0.0.1', port: 8765, useSsl: true),
    );

    final stored = manager.getMachine('automatic');
    expect(stored, isNotNull);
    expect(stored!.connectionMode, BridgeConnectionMode.automatic);
    expect(stored.hasResolvedTransport, isTrue);
    expect(stored.useSsl, isFalse);
    expect(stored.wsUrl, 'ws://127.0.0.1:8765');
    expect(manager.machinesWithStatus.single.status, MachineStatus.online);

    await manager.checkHealth('automatic');
    expect(probe.modes, [
      BridgeConnectionMode.automatic,
      BridgeConnectionMode.standardOnly,
    ]);
  });

  test('secure-only mode never downgrades to an available WS Bridge', () async {
    final prefs = await SharedPreferences.getInstance();
    final manager = MachineManagerService(prefs, const FlutterSecureStorage());
    addTearDown(manager.dispose);

    await manager.addMachine(
      Machine(
        id: 'secure-only',
        host: '127.0.0.1',
        port: 8765,
        useSsl: true,
        connectionMode: BridgeConnectionMode.secureOnly,
      ),
    );

    final status = manager.machinesWithStatus.single;
    expect(status.machine.useSsl, isTrue);
    expect(status.status, isNot(MachineStatus.online));
    expect(status.lastError, machineErrorSecureConnectionUnavailable);
  });

  test(
    'automatic mode never downgrades a previously secure endpoint',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final probe = _StaticProbe(const BridgeEndpointProbeResult.unreachable());
      final manager = MachineManagerService(
        prefs,
        const FlutterSecureStorage(),
        endpointProbe: probe,
      );
      addTearDown(manager.dispose);

      await manager.addMachine(
        const Machine(
          id: 'pinned-secure',
          host: 'bridge.example.com',
          useSsl: true,
          connectionMode: BridgeConnectionMode.automatic,
          hasResolvedTransport: true,
        ),
      );

      expect(probe.modes, [BridgeConnectionMode.secureOnly]);
      final status = manager.machinesWithStatus.single;
      expect(status.machine.useSsl, isTrue);
      expect(status.lastError, machineErrorSecureConnectionUnavailable);
    },
  );

  test(
    'an in-flight probe does not overwrite a newer connection policy',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final probe = _ControllableProbe();
      final manager = MachineManagerService(
        prefs,
        const FlutterSecureStorage(),
        endpointProbe: probe,
      );
      addTearDown(manager.dispose);

      await manager.addMachine(
        const Machine(id: 'race', host: 'bridge.example.com'),
      );
      probe.pauseNext();
      final checking = manager.checkHealth('race');
      await probe.started.future;

      await manager.recordConnection(
        host: 'bridge.example.com',
        port: 8765,
        useSsl: true,
        connectionMode: BridgeConnectionMode.secureOnly,
      );
      probe.release();
      await checking;

      final stored = manager.getMachine('race')!;
      expect(stored.connectionMode, BridgeConnectionMode.secureOnly);
      expect(stored.useSsl, isTrue);
    },
  );

  test(
    'markConnected clears a stale health-check error after WS connect',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final probe = _StaticProbe(const BridgeEndpointProbeResult.unreachable());
      final manager = MachineManagerService(
        prefs,
        const FlutterSecureStorage(),
        endpointProbe: probe,
      );
      addTearDown(manager.dispose);

      await manager.addMachine(
        const Machine(id: 'stale', host: 'bridge.example.com', port: 8765),
      );
      final failed = manager.machinesWithStatus.single;
      expect(failed.status, isNot(MachineStatus.online));
      expect(failed.lastError, isNotNull);

      manager.markConnected('Bridge.Example.com', 8765);

      final recovered = manager.machinesWithStatus.single;
      expect(recovered.status, MachineStatus.online);
      expect(recovered.lastError, isNull);
    },
  );

  test('a failing probe that started before markConnected keeps the machine online', () async {
    final prefs = await SharedPreferences.getInstance();
    final probe = _ControllableProbe();
    final manager = MachineManagerService(
      prefs,
      const FlutterSecureStorage(),
      endpointProbe: probe,
    );
    addTearDown(manager.dispose);

    await manager.addMachine(
      const Machine(id: 'late', host: 'bridge.example.com', port: 8765),
    );
    probe.result = const BridgeEndpointProbeResult.unreachable();
    probe.pauseNext();
    final checking = manager.checkHealth('late');
    await probe.started.future;

    manager.markConnected('bridge.example.com', 8765);
    probe.release();
    await checking;

    final status = manager.machinesWithStatus.single;
    expect(status.status, MachineStatus.online);
    expect(status.lastError, isNull);

    // A probe that starts after the connection still reports failures.
    await manager.checkHealth('late');
    expect(
      manager.machinesWithStatus.single.status,
      isNot(MachineStatus.online),
    );
  });

  test('markConnected reads the version of a restarted Bridge again', () async {
    final prefs = await SharedPreferences.getInstance();
    var version = '1.0.0';
    final manager = MachineManagerService(
      prefs,
      const FlutterSecureStorage(),
      endpointProbe: _StaticProbe(
        const BridgeEndpointProbeResult.unreachable(),
      ),
      versionHttpGet: (url) async {
        expect(url.path, '/version');
        return http.Response('{"version":"$version"}', 200);
      },
    );
    addTearDown(manager.dispose);
    await manager.addMachine(
      const Machine(id: 'm', host: 'bridge.example.com', port: 8765),
    );

    manager.markConnected('bridge.example.com', 8765);
    await pumpEventQueue();
    expect(manager.machinesWithStatus.single.versionInfo?.version, '1.0.0');

    // The Bridge was updated by restarting it; the app reconnects.
    version = '1.1.0';
    final updates = <String?>[];
    final sub = manager.machines.listen(
      (machines) => updates.add(machines.single.versionInfo?.version),
    );
    addTearDown(sub.cancel);
    manager.markConnected('bridge.example.com', 8765);
    await pumpEventQueue();

    expect(manager.machinesWithStatus.single.versionInfo?.version, '1.1.0');
    expect(updates, contains('1.1.0'));
  });

  test('markConnected ignores endpoints without a saved machine', () async {
    final prefs = await SharedPreferences.getInstance();
    final probe = _StaticProbe(const BridgeEndpointProbeResult.unreachable());
    final manager = MachineManagerService(
      prefs,
      const FlutterSecureStorage(),
      endpointProbe: probe,
    );
    addTearDown(manager.dispose);

    await manager.addMachine(
      const Machine(id: 'other', host: 'bridge.example.com', port: 8765),
    );

    manager.markConnected('bridge.example.com', 9999);

    final status = manager.machinesWithStatus.single;
    expect(status.status, isNot(MachineStatus.online));
    expect(status.lastError, isNotNull);
  });

  test('automatic mode uses WS inside an SSH jump-host tunnel', () async {
    final prefs = await SharedPreferences.getInstance();
    final manager = MachineManagerService(prefs, const FlutterSecureStorage());
    addTearDown(manager.dispose);

    await manager.addMachine(
      const Machine(
        id: 'ssh-jump',
        host: 'bridge.internal',
        useSsl: true,
        connectionMode: BridgeConnectionMode.automatic,
        sshEnabled: true,
        sshJumpHost: 'jump.example.com',
      ),
    );

    final stored = manager.getMachine('ssh-jump')!;
    expect(stored.useSsl, isFalse);
    expect(stored.hasResolvedTransport, isTrue);
  });

  group('recordConnection with values from outside the app', () {
    const host = 'bridge.example.com';
    const port = 8765;

    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    /// A manager with one machine saved as secure-only with a stored key.
    Future<(MachineManagerService, Machine)> secureMachine() async {
      final manager = MachineManagerService(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
        endpointProbe: _StaticProbe(
          const BridgeEndpointProbeResult.unreachable(),
        ),
      );
      addTearDown(manager.dispose);
      final saved = await manager.recordConnection(
        host: host,
        port: port,
        apiKey: 'stored-key',
        useSsl: true,
        connectionMode: BridgeConnectionMode.secureOnly,
      );
      return (manager, saved);
    }

    test('refuses a transport downgrade and a key replacement that were '
        'not approved, and writes nothing', () async {
      final (manager, saved) = await secureMachine();

      await expectLater(
        manager.recordConnection(
          host: host,
          port: port,
          apiKey: 'link-key',
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
          approvedSavedMachineChanges: const {},
        ),
        throwsA(
          isA<SavedMachineChangeRefused>().having(
            (refused) => refused.changes,
            'changes',
            {
              SavedMachineChange.transportDowngrade,
              SavedMachineChange.apiKeyReplacement,
            },
          ),
        ),
      );

      expect(manager.getMachine(saved.id), saved);
      expect(await manager.getApiKey(saved.id), 'stored-key');
    });

    test('an approved key replacement does not approve a downgrade', () async {
      final (manager, saved) = await secureMachine();
      const approved = {SavedMachineChange.apiKeyReplacement};

      await expectLater(
        manager.recordConnection(
          host: host,
          port: port,
          apiKey: 'link-key',
          useSsl: false,
          connectionMode: BridgeConnectionMode.standardOnly,
          approvedSavedMachineChanges: approved,
        ),
        throwsA(isA<SavedMachineChangeRefused>()),
      );
      expect(await manager.getApiKey(saved.id), 'stored-key');

      await manager.recordConnection(
        host: host,
        port: port,
        apiKey: 'link-key',
        approvedSavedMachineChanges: approved,
      );
      final stored = manager.getMachine(saved.id)!;
      expect(stored.useSsl, isTrue);
      expect(stored.connectionMode, BridgeConnectionMode.secureOnly);
      expect(await manager.getApiKey(saved.id), 'link-key');
    });

    test('accepts a stricter transport, a first key and a new host', () async {
      final manager = MachineManagerService(
        await SharedPreferences.getInstance(),
        const FlutterSecureStorage(),
      );
      addTearDown(manager.dispose);
      final saved = await manager.recordConnection(
        host: host,
        port: port,
        useSsl: false,
        connectionMode: BridgeConnectionMode.standardOnly,
      );

      await manager.recordConnection(
        host: host,
        port: port,
        apiKey: 'first-key',
        useSsl: true,
        connectionMode: BridgeConnectionMode.secureOnly,
        approvedSavedMachineChanges: const {},
      );
      final stored = manager.getMachine(saved.id)!;
      expect(stored.useSsl, isTrue);
      expect(stored.connectionMode, BridgeConnectionMode.secureOnly);
      expect(await manager.getApiKey(saved.id), 'first-key');

      final added = await manager.recordConnection(
        host: 'new.example.com',
        port: port,
        apiKey: 'new-key',
        useSsl: false,
        connectionMode: BridgeConnectionMode.standardOnly,
        approvedSavedMachineChanges: const {},
      );
      expect(manager.currentMachines, hasLength(2));
      expect(await manager.getApiKey(added.id), 'new-key');
    });

    test('values from the app itself are recorded as before', () async {
      final (manager, saved) = await secureMachine();

      await manager.recordConnection(
        host: host,
        port: port,
        apiKey: 'typed-key',
        useSsl: false,
        connectionMode: BridgeConnectionMode.standardOnly,
      );

      final stored = manager.getMachine(saved.id)!;
      expect(stored.useSsl, isFalse);
      expect(stored.connectionMode, BridgeConnectionMode.standardOnly);
      expect(await manager.getApiKey(saved.id), 'typed-key');
    });
  });
}

class _StaticProbe extends BridgeEndpointProbe {
  final BridgeEndpointProbeResult result;
  final modes = <BridgeConnectionMode>[];

  _StaticProbe(this.result);

  @override
  Future<BridgeEndpointProbeResult> probe({
    required String host,
    required int port,
    required BridgeConnectionMode mode,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    modes.add(mode);
    return result;
  }
}

class _ControllableProbe extends BridgeEndpointProbe {
  BridgeEndpointProbeResult result = const BridgeEndpointProbeResult.reachable(
    BridgeTransport.standard,
    {'status': 'ok'},
  );
  Completer<void>? _gate;
  Completer<void> started = Completer<void>();

  void pauseNext() {
    _gate = Completer<void>();
    started = Completer<void>();
  }

  void release() => _gate?.complete();

  @override
  Future<BridgeEndpointProbeResult> probe({
    required String host,
    required int port,
    required BridgeConnectionMode mode,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final gate = _gate;
    if (gate != null) {
      if (!started.isCompleted) started.complete();
      await gate.future;
      _gate = null;
    }
    return result;
  }
}
