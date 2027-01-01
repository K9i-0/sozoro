import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../models/machine.dart';
import 'machine_manager_service.dart';
import 'ssh_host_keys.dart';

typedef _StartingTunnel = ({String signature, Future<_BridgeTunnel> tunnel});

/// Connects an [SSHClient] to a jump host. Exposed for testing.
typedef SshJumpClientConnector = Future<SSHClient> Function({
  required String host,
  required int port,
  required String username,
  required SshAuthType authType,
  required String? password,
  required String? privateKey,
  required Duration timeout,
  required void Function(String?)? debugLog,
});

/// Maintains local TCP forwards for Bridge HTTP/WebSocket traffic that must
/// traverse an SSH jump host.
class SshBridgeTunnelService {
  /// Default foreground keepalive interval for SSH jump connections.
  ///
  /// `dartssh2`'s built-in 10s keepalive is disabled (`keepAliveInterval: null`)
  /// so only this single health check timer runs while foregrounded.
  static const defaultHealthCheckInterval = Duration(seconds: 45);

  final MachineManagerService _machineManager;
  final Duration connectionTimeout;
  final Duration healthCheckInterval;
  final void Function(String?)? debugLog;
  final SshJumpClientConnector _connectJumpClient;
  final Map<String, _BridgeTunnel> _tunnels = {};
  final Map<String, _StartingTunnel> _startingTunnels = {};
  bool _suspendedForBackground = false;

  SshBridgeTunnelService(
    this._machineManager, {
    this.connectionTimeout = const Duration(seconds: 10),
    this.healthCheckInterval = defaultHealthCheckInterval,
    this.debugLog,
    @visibleForTesting SshJumpClientConnector? connectJumpClient,
  }) : _connectJumpClient =
           connectJumpClient ??
           _BridgeTunnel._verifyingJumpClientConnector(
             _machineManager.sshHostKeys,
           );

  /// Whether tunnels are currently suspended because the app is backgrounded.
  bool get isSuspendedForBackground => _suspendedForBackground;

  /// Whether a tunnel entry currently exists for [machineId].
  bool hasTunnel(String machineId) => _tunnels.containsKey(machineId);

  Future<String> buildWsUrl(
    Machine machine, {
    String? password,
    Future<String?> Function()? promptForPassword,
  }) async {
    final tunnel = await _ensureTunnel(
      machine,
      password: password,
      promptForPassword: promptForPassword,
    );
    if (tunnel == null) return machine.wsUrl;
    return '${machine.useSsl ? 'wss' : 'ws'}://127.0.0.1:${tunnel.localPort}';
  }

  Future<String> buildHttpBaseUrl(
    Machine machine, {
    String? password,
    Future<String?> Function()? promptForPassword,
  }) async {
    final tunnel = await _ensureTunnel(
      machine,
      password: password,
      promptForPassword: promptForPassword,
    );
    if (tunnel == null) return machine.httpUrl;
    return '${machine.useSsl ? 'https' : 'http'}://127.0.0.1:${tunnel.localPort}';
  }

  /// The ID of the machine whose open tunnel listens on [localPort], if any.
  String? machineIdForLocalPort(int localPort) {
    for (final entry in _tunnels.entries) {
      if (entry.value.localPort == localPort) return entry.key;
    }
    return null;
  }

  /// The route of the open tunnel that [url] leads into, or null when [url] is
  /// not one of this service's tunnels.
  ///
  /// It stays the same when the tunnel is opened again on another local port.
  /// It changes with the machine entry, the jump host and the target, so no
  /// two routes are taken for one endpoint.
  String? routeForUrl(Uri url) {
    if (url.scheme != 'ws' ||
        url.host != '127.0.0.1' ||
        (url.path.isNotEmpty && url.path != '/')) {
      return null;
    }
    for (final tunnel in _tunnels.values) {
      if (tunnel.localPort == url.port) return tunnel.route;
    }
    return null;
  }

  Future<void> closeForMachine(String machineId) async {
    final tunnel = _tunnels.remove(machineId);
    await tunnel?.close();
  }

  Future<void> closeAllExcept(String machineId) async {
    final machineIds = _tunnels.keys.where((id) => id != machineId).toList();
    for (final id in machineIds) {
      await closeForMachine(id);
    }
  }

  Future<void> closeAll() async {
    final tunnels = _tunnels.values.toList();
    _tunnels.clear();
    for (final tunnel in tunnels) {
      await tunnel.close();
    }
  }

  /// Suspends all active SSH jump tunnels while the app is in the background.
  ///
  /// Cancels periodic health checks, tears down forwarded sockets, and closes
  /// each remote jump SSH connection while preserving the local loopback port
  /// mapping so `BridgeService.resumeFromBackground()` can transparently
  /// re-dial the jump host on demand when returning to foreground.
  void suspendAllForBackground() {
    _suspendedForBackground = true;
    for (final tunnel in _tunnels.values.toList()) {
      tunnel.suspend();
    }
  }

  /// Resumes tunnel forwarding after returning to the foreground.
  ///
  /// Jump connections are re-established lazily on the next forwarded
  /// connection or URL request.
  void resumeFromBackground() {
    if (!_suspendedForBackground) return;
    _suspendedForBackground = false;
    for (final tunnel in _tunnels.values.toList()) {
      tunnel.resume();
    }
  }

  /// Drops every jump connection but keeps the local ports, as a network
  /// change would.
  @visibleForTesting
  void dropJumpConnectionsForTesting() {
    for (final tunnel in _tunnels.values) {
      tunnel.dropJumpConnectionForTesting();
    }
  }

  @visibleForTesting
  bool hasActiveHealthTimerForTesting(String machineId) =>
      _tunnels[machineId]?.hasActiveHealthTimer ?? false;

  @visibleForTesting
  bool isJumpClosedForTesting(String machineId) =>
      _tunnels[machineId]?.isJumpClosed ?? true;

  @visibleForTesting
  static SSHClient createClientForTesting(
    SSHSocket socket, {
    required String username,
    required SshAuthType authType,
    String? password,
    String? privateKey,
    void Function(String?)? debugLog,
    required SshHostKeyCheck hostKey,
  }) => _BridgeTunnel._createClient(
    socket,
    username: username,
    authType: authType,
    password: password,
    privateKey: privateKey,
    debugLog: debugLog,
    hostKey: hostKey,
  );

  Future<_BridgeTunnel?> _ensureTunnel(
    Machine machine, {
    String? password,
    Future<String?> Function()? promptForPassword,
  }) async {
    final jumpHost = machine.sshJumpHost?.trim();
    if (jumpHost == null || jumpHost.isEmpty) return null;
    if (machine.useSsl) {
      throw UnsupportedError(
        'SSH jump host Bridge tunneling does not support SSL machines yet',
      );
    }
    if (!machine.sshEnabled || machine.sshUsername?.trim().isEmpty != false) {
      throw StateError('SSH username is required for Bridge tunneling');
    }

    final signature = _tunnelSignature(machine);
    final hasOwnCredentials = password != null || promptForPassword != null;
    Future<_BridgeTunnel>? failedStart;
    while (true) {
      final existing = _tunnels[machine.id];
      if (existing != null && existing.signature == signature) {
        if (!_suspendedForBackground) {
          existing.resume();
          if (existing.hostKeyProblem != null) {
            // The last reconnect was refused because of the jump host's key.
            // Try again now, so this caller is told if it still is, instead
            // of getting a local port that leads nowhere.
            await existing.recheckHostKey();
            continue;
          }
        }
        return existing;
      }

      // Concurrent callers (for example a connect and a health check) share
      // one start, so a second tunnel never replaces the one a connection is
      // using.
      final starting = _startingTunnels[machine.id];
      if (starting == null ||
          starting.signature != signature ||
          identical(starting.tunnel, failedStart)) {
        break;
      }
      try {
        return await starting.tunnel;
      } on SSHAuthError {
        // The shared start only had the credentials of the caller that began
        // it (a health check has no password prompt). A caller that brought
        // its own gets one attempt with them instead of inheriting the error.
        if (!hasOwnCredentials) rethrow;
        failedStart = starting.tunnel;
      }
    }

    final tunnel = _startTunnel(
      machine,
      signature: signature,
      jumpHost: jumpHost,
      password: password,
      promptForPassword: promptForPassword,
    );
    _startingTunnels[machine.id] = (signature: signature, tunnel: tunnel);
    try {
      return await tunnel;
    } finally {
      if (identical(_startingTunnels[machine.id]?.tunnel, tunnel)) {
        _startingTunnels.remove(machine.id);
      }
    }
  }

  Future<_BridgeTunnel> _startTunnel(
    Machine machine, {
    required String signature,
    required String jumpHost,
    String? password,
    Future<String?> Function()? promptForPassword,
  }) async {
    await closeForMachine(machine.id);

    final credentials = await _resolveJumpCredentials(
      machine,
      targetPassword: password,
      promptForPassword: promptForPassword,
    );
    final tunnel = await _BridgeTunnel.start(
      machineId: machine.id,
      signature: signature,
      jumpHost: jumpHost,
      jumpPort: machine.sshJumpPort,
      jumpUsername: machine.sshJumpUsername?.trim().isNotEmpty == true
          ? machine.sshJumpUsername!.trim()
          : machine.sshUsername!.trim(),
      authType: credentials.authType,
      password: credentials.password,
      privateKey: credentials.privateKey,
      targetHost: machine.host,
      targetPort: machine.port,
      connectionTimeout: connectionTimeout,
      healthCheckInterval: healthCheckInterval,
      debugLog: debugLog,
      connectJumpClient: _connectJumpClient,
    );
    if (_suspendedForBackground) {
      tunnel.suspend();
    }
    // A start for other settings may have finished meanwhile; close it rather
    // than leave its local port and health check running unreachable.
    final replaced = _tunnels[machine.id];
    _tunnels[machine.id] = tunnel;
    if (replaced != null) unawaited(replaced.close());
    return tunnel;
  }

  Future<_JumpCredentials> _resolveJumpCredentials(
    Machine machine, {
    String? targetPassword,
    Future<String?> Function()? promptForPassword,
  }) async {
    if (machine.hasJumpCredentials) {
      if (machine.sshJumpAuthType == SshAuthType.password) {
        final password = await _readPassword(
          () => _machineManager.getSshJumpPassword(machine.id),
          providedPassword: null,
          promptForPassword: promptForPassword,
        );
        return _JumpCredentials(
          authType: SshAuthType.password,
          password: password,
        );
      }

      final privateKey = await _machineManager.getSshJumpPrivateKey(machine.id);
      if (privateKey == null || privateKey.isEmpty) {
        throw SSHAuthAbortError('Jump host private key required');
      }
      return _JumpCredentials(
        authType: SshAuthType.privateKey,
        privateKey: privateKey,
      );
    }

    if (machine.sshAuthType == SshAuthType.password) {
      final password = await _readPassword(
        () => _machineManager.getSshPassword(machine.id),
        providedPassword: targetPassword,
        promptForPassword: promptForPassword,
      );
      return _JumpCredentials(
        authType: SshAuthType.password,
        password: password,
      );
    }

    final privateKey = await _machineManager.getSshPrivateKey(machine.id);
    if (privateKey == null || privateKey.isEmpty) {
      throw SSHAuthAbortError('Private key required');
    }
    return _JumpCredentials(
      authType: SshAuthType.privateKey,
      privateKey: privateKey,
    );
  }

  Future<String> _readPassword(
    Future<String?> Function() readStoredPassword, {
    required String? providedPassword,
    Future<String?> Function()? promptForPassword,
  }) async {
    var password = providedPassword;
    password ??= await readStoredPassword();
    if ((password == null || password.isEmpty) && promptForPassword != null) {
      password = await promptForPassword();
    }
    if (password == null || password.isEmpty) {
      throw SSHAuthAbortError('Password required');
    }
    return password;
  }

  String _tunnelSignature(Machine machine) => [
    machine.id,
    machine.host,
    machine.port,
    machine.useSsl,
    machine.sshJumpHost,
    machine.sshJumpPort,
    machine.sshJumpUsername,
    machine.sshJumpAuthType.name,
    machine.hasJumpCredentials,
    machine.sshUsername,
    machine.sshAuthType.name,
  ].join('\n');
}

class _JumpCredentials {
  final SshAuthType authType;
  final String? password;
  final String? privateKey;

  const _JumpCredentials({
    required this.authType,
    this.password,
    this.privateKey,
  });
}

class _BridgeTunnel {
  final String machineId;
  final String signature;
  final String _jumpHost;
  final int _jumpPort;
  final String _jumpUsername;
  final SshAuthType _authType;
  final String? _password;
  final String? _privateKey;
  final String _targetHost;
  final int _targetPort;
  final Duration _connectionTimeout;
  final Duration _healthCheckInterval;
  final void Function(String?)? _debugLog;
  final SshJumpClientConnector _connectJumpClient;
  SSHClient _jumpClient;
  Future<SSHClient>? _redial;

  /// Set while the last reconnect was refused because of the jump host's key.
  SshHostKeyProblem? hostKeyProblem;
  late final ServerSocket _server;
  late final StreamSubscription<Socket> _serverSubscription;
  final Set<Socket> _localSockets = {};
  final Set<SSHSocket> _remoteSockets = {};
  Timer? _healthTimer;
  bool _checkingHealth = false;
  bool _suspended = false;
  bool _closed = false;

  /// How long a quick liveness probe waits before treating the jump
  /// connection as dead.
  static const _probeTimeout = Duration(seconds: 5);

  _BridgeTunnel._({
    required this.machineId,
    required this.signature,
    required this._jumpHost,
    required this._jumpPort,
    required this._jumpUsername,
    required this._authType,
    required this._password,
    required this._privateKey,
    required this._targetHost,
    required this._targetPort,
    required this._connectionTimeout,
    required this._healthCheckInterval,
    required this._debugLog,
    required this._connectJumpClient,
    required this._jumpClient,
  });

  int get localPort => _server.port;

  /// JSON, so that no field can run into the next one.
  String get route =>
      'ssh:${jsonEncode([machineId, _jumpHost, _jumpPort, _targetHost, _targetPort])}';

  bool get hasActiveHealthTimer => _healthTimer?.isActive ?? false;

  bool get isJumpClosed => _jumpClient.isClosed;

  static Future<_BridgeTunnel> start({
    required String machineId,
    required String signature,
    required String jumpHost,
    required int jumpPort,
    required String jumpUsername,
    required SshAuthType authType,
    required String? password,
    required String? privateKey,
    required String targetHost,
    required int targetPort,
    required Duration connectionTimeout,
    required Duration healthCheckInterval,
    required void Function(String?)? debugLog,
    required SshJumpClientConnector connectJumpClient,
  }) async {
    final jumpClient = await connectJumpClient(
      host: jumpHost,
      port: jumpPort,
      username: jumpUsername,
      authType: authType,
      password: password,
      privateKey: privateKey,
      timeout: connectionTimeout,
      debugLog: debugLog,
    );
    final tunnel = _BridgeTunnel._(
      machineId: machineId,
      signature: signature,
      jumpHost: jumpHost,
      jumpPort: jumpPort,
      jumpUsername: jumpUsername,
      authType: authType,
      password: password,
      privateKey: privateKey,
      targetHost: targetHost,
      targetPort: targetPort,
      connectionTimeout: connectionTimeout,
      healthCheckInterval: healthCheckInterval,
      debugLog: debugLog,
      connectJumpClient: connectJumpClient,
      jumpClient: jumpClient,
    );
    try {
      tunnel._server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      tunnel._serverSubscription = tunnel._server.listen(
        tunnel._handleLocalSocket,
      );
      tunnel._startHealthTimer();
      return tunnel;
    } catch (_) {
      _closeQuietly(jumpClient);
      rethrow;
    }
  }

  void _startHealthTimer() {
    if (_closed || _suspended) return;
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(
      _healthCheckInterval,
      (_) => unawaited(_checkJumpHealth()),
    );
  }

  void suspend() {
    if (_closed || _suspended) return;
    _suspended = true;
    _healthTimer?.cancel();
    _healthTimer = null;
    for (final socket in _localSockets.toList()) {
      socket.destroy();
    }
    _localSockets.clear();
    for (final socket in _remoteSockets.toList()) {
      socket.destroy();
    }
    _remoteSockets.clear();
    _closeQuietly(_jumpClient);
  }

  void resume() {
    if (_closed || !_suspended) return;
    _suspended = false;
    if (!_jumpClient.isClosed) {
      _startHealthTimer();
    }
  }

  /// The connector used outside tests. It serves the first connection and
  /// every reconnect, so the jump host's key is checked each time.
  static SshJumpClientConnector _verifyingJumpClientConnector(
    SshHostKeyVerifier hostKeys,
  ) =>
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
        final hostKey = await hostKeys.checkFor(host, port);
        final socket = await SSHSocket.connect(host, port, timeout: timeout);
        final client = _createClient(
          socket,
          username: username,
          authType: authType,
          password: password,
          privateKey: privateKey,
          debugLog: debugLog,
          hostKey: hostKey,
        );
        try {
          await client.ping().timeout(timeout);
          return client;
        } catch (_) {
          _closeQuietly(client);
          // The library reports a refused host key as an aborted
          // authentication; say what really happened.
          final problem = hostKey.problem;
          if (problem != null) throw problem;
          rethrow;
        }
      };

  /// Closes [client] without waiting; a dead connection may fail to close
  /// cleanly, which is not an error here.
  static void _closeQuietly(SSHClient client) {
    unawaited(client.close().catchError((Object _) {}));
  }

  static Future<bool> _responds(SSHClient client, Duration timeout) async {
    try {
      await client.ping().timeout(timeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _checkJumpHealth() async {
    if (_closed || _suspended || _checkingHealth || _redial != null) return;
    _checkingHealth = true;
    try {
      final client = _jumpClient;
      if (client.isClosed) return;
      if (await _responds(client, _connectionTimeout)) return;
      if (_closed || _suspended || !identical(client, _jumpClient)) return;
      _debugLog?.call('Bridge tunnel: jump host stopped answering');
      _closeQuietly(client);
    } finally {
      _checkingHealth = false;
    }
  }

  static SSHClient _createClient(
    SSHSocket socket, {
    required String username,
    required SshAuthType authType,
    required String? password,
    required String? privateKey,
    required void Function(String?)? debugLog,
    required SshHostKeyCheck hostKey,
  }) {
    if (authType == SshAuthType.password) {
      if (password == null || password.isEmpty) {
        throw SSHAuthAbortError('Password required');
      }
      return SSHClient(
        socket,
        username: username,
        onPasswordRequest: () => password,
        algorithms: hostKey.algorithms,
        onVerifyHostKeyBlob: hostKey.verify,
        keepAliveInterval: null,
        printDebug: debugLog,
      );
    }

    if (privateKey == null || privateKey.isEmpty) {
      throw SSHAuthAbortError('Private key required');
    }
    return SSHClient(
      socket,
      username: username,
      identities: SSHKeyPair.fromPem(privateKey),
      algorithms: hostKey.algorithms,
      onVerifyHostKeyBlob: hostKey.verify,
      keepAliveInterval: null,
      printDebug: debugLog,
    );
  }

  Future<void> _handleLocalSocket(Socket localSocket) async {
    if (_closed || _suspended) {
      localSocket.destroy();
      return;
    }
    _localSockets.add(localSocket);

    try {
      final remoteSocket = await _openForward();
      if (_closed || _suspended) {
        remoteSocket.destroy();
        throw StateError('Bridge tunnel unavailable');
      }
      _remoteSockets.add(remoteSocket);

      localSocket.listen(
        remoteSocket.sink.add,
        onError: remoteSocket.sink.addError,
        onDone: () => unawaited(remoteSocket.sink.close()),
        cancelOnError: true,
      );
      remoteSocket.stream.listen(
        localSocket.add,
        onError: localSocket.addError,
        onDone: () => unawaited(localSocket.close()),
        cancelOnError: true,
      );

      void removeSockets() {
        _localSockets.remove(localSocket);
        _remoteSockets.remove(remoteSocket);
      }

      unawaited(localSocket.done.whenComplete(removeSockets));
      unawaited(remoteSocket.done.whenComplete(removeSockets));
    } catch (_) {
      _localSockets.remove(localSocket);
      localSocket.destroy();
    }
  }

  /// Opens a channel to the Bridge through the jump host.
  ///
  /// The jump connection can die without notice when the device changes
  /// networks or sleeps: the local port stays open, but nothing behind it
  /// answers, so every automatic Bridge reconnect to the same local URL would
  /// fail. When the connection is closed, or opening the channel times out
  /// and the jump host no longer answers, reconnect to the jump host once and
  /// retry. Errors from a jump host that still answers (for example while the
  /// Bridge restarts, or on a slow network) are passed through as is.
  Future<SSHSocket> _openForward() async {
    final client = _jumpClient;
    if (!client.isClosed) {
      try {
        return await client
            .forwardLocal(_targetHost, _targetPort)
            .timeout(_connectionTimeout);
      } on TimeoutException {
        if (await _responds(client, _probeTimeout)) rethrow;
        _debugLog?.call('Bridge tunnel: jump host did not answer');
      } catch (_) {
        if (!client.isClosed) rethrow;
      }
    }
    final fresh = await _replaceJumpClient(client);
    return fresh
        .forwardLocal(_targetHost, _targetPort)
        .timeout(_connectionTimeout);
  }

  /// Replaces [stale] with a new jump connection. Local sockets that fail at
  /// the same time share one reconnect.
  Future<SSHClient> _replaceJumpClient(SSHClient stale) {
    if (_closed || _suspended) {
      return Future.error(StateError('Bridge tunnel unavailable'));
    }
    if (!identical(_jumpClient, stale)) return Future.value(_jumpClient);
    return _redial ??= () async {
      try {
        _closeQuietly(stale);
        final next = await _connectJumpClient(
          host: _jumpHost,
          port: _jumpPort,
          username: _jumpUsername,
          authType: _authType,
          password: _password,
          privateKey: _privateKey,
          timeout: _connectionTimeout,
          debugLog: _debugLog,
        );
        if (_closed || _suspended) {
          _closeQuietly(next);
          throw StateError('Bridge tunnel unavailable');
        }
        _jumpClient = next;
        hostKeyProblem = null;
        _startHealthTimer();
        _debugLog?.call('Bridge tunnel: reconnected to the jump host');
        return next;
      } on SshHostKeyProblem catch (problem) {
        // Nobody can be asked here. Nothing is forwarded, and the next
        // request for this machine's URL reports the problem.
        hostKeyProblem = problem;
        rethrow;
      } finally {
        _redial = null;
      }
    }();
  }

  /// Reconnects to the jump host after its key was refused. Throws if it is
  /// refused again.
  Future<void> recheckHostKey() => _replaceJumpClient(_jumpClient);

  /// Closes the jump connection but keeps the local port, as when the
  /// network drops.
  void dropJumpConnectionForTesting() => _closeQuietly(_jumpClient);

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _healthTimer?.cancel();
    await _serverSubscription.cancel();
    await _server.close();
    for (final socket in _localSockets.toList()) {
      socket.destroy();
    }
    for (final socket in _remoteSockets.toList()) {
      socket.destroy();
    }
    _closeQuietly(_jumpClient);
  }
}
