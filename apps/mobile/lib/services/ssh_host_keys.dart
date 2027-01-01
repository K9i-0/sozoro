import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../utils/network_endpoint.dart';

/// Why an SSH connection was refused before authentication.
///
/// Deliberately not an [SSHError]: the SSH services retry through `nc` or ask
/// for other credentials on those, and a refused host key must do neither.
sealed class SshHostKeyProblem implements Exception {
  const SshHostKeyProblem({
    required this.host,
    required this.port,
    required this.keyType,
    required this.fingerprint,
  });

  /// The server the app was connecting to, as the key is recorded.
  final String host;
  final int port;

  /// The type of the key the server presented, for example `ssh-ed25519`.
  final String keyType;

  /// `SHA256:…` of the key the server presented, as `ssh-keygen -l` prints it.
  final String fingerprint;

  String get endpoint => formatHostPort(host, port);
}

/// No key is saved for this host and port. The user may accept [hostKey].
final class SshHostKeyUnknown extends SshHostKeyProblem {
  const SshHostKeyUnknown({
    required super.host,
    required super.port,
    required super.keyType,
    required super.fingerprint,
    required this.hostKey,
  });

  /// The presented key in SSH wire format.
  final Uint8List hostKey;

  @override
  String toString() =>
      'SSH host key of $endpoint is not confirmed yet ($keyType $fingerprint)';
}

/// Another key is saved for this host and port. Never accepted while
/// connecting: the saved key has to be removed first.
final class SshHostKeyChanged extends SshHostKeyProblem {
  const SshHostKeyChanged({
    required super.host,
    required super.port,
    required super.keyType,
    required super.fingerprint,
    required this.savedFingerprints,
  });

  /// `SHA256:…` of the keys saved for this host and port.
  final List<String> savedFingerprints;

  @override
  String toString() =>
      'SSH host key of $endpoint has changed ($keyType $fingerprint). '
      'Connection blocked.';
}

/// Trust on first use for SSH host keys.
///
/// Accepted keys are kept per host and port as OpenSSH `known_hosts` text in
/// the secure storage that holds the SSH credentials. A key is only added by
/// [trust] and only removed by [forget]; both are for an explicit action by
/// the user.
class SshHostKeyVerifier {
  SshHostKeyVerifier(this._storage);

  static const storageKey = 'ssh_known_hosts_v1';

  final FlutterSecureStorage _storage;
  Future<void> _lastWrite = Future.value();

  /// The check for one connection to [host] on [port]. A storage error is
  /// passed on, so the connection fails instead of going ahead unchecked.
  Future<SshHostKeyCheck> checkFor(String host, int port) async =>
      SshHostKeyCheck._(normalizeHostInput(host), port, await _load());

  /// Saves the key of [offer] after the user has accepted it.
  ///
  /// Never replaces a key: throws [StateError] if another one has been saved
  /// for the host in the meantime.
  Future<void> trust(SshHostKeyUnknown offer) => _update((text) {
    final status = SSHKnownHosts.parse(text)
        .verify(offer.host, offer.hostKey, port: offer.port);
    switch (status) {
      case SSHKnownHostStatus.known:
        return text;
      case SSHKnownHostStatus.unknown:
        final line = SSHKnownHosts.line(
          offer.host,
          offer.hostKey,
          port: offer.port,
        );
        final lines = text.isEmpty || text.endsWith('\n') ? text : '$text\n';
        return '$lines$line\n';
      case SSHKnownHostStatus.changed:
      case SSHKnownHostStatus.revoked:
        throw StateError('Another SSH host key is saved for ${offer.endpoint}');
    }
  });

  /// Removes the keys saved for [host] on [port], so the next connection asks
  /// the user again.
  Future<void> forget(String host, int port) => _update(
    (text) =>
        SSHKnownHosts.removeHost(text, normalizeHostInput(host), port: port),
  );

  Future<SSHKnownHosts> _load() async =>
      SSHKnownHosts.parse(await _storage.read(key: storageKey) ?? '');

  /// Changes are applied one after another so none is lost.
  Future<void> _update(String Function(String text) change) {
    final write = _lastWrite.then((_) async {
      final text = await _storage.read(key: storageKey) ?? '';
      final changed = change(text);
      if (changed != text) {
        await _storage.write(key: storageKey, value: changed);
      }
    });
    _lastWrite = write.then((_) {}, onError: (_) {});
    return write;
  }
}

/// Decides whether the host key of one SSH connection is accepted.
///
/// Give [verify] and [algorithms] to the `SSHClient`. When the handshake then
/// fails, [problem] says whether the host key was the reason.
class SshHostKeyCheck {
  SshHostKeyCheck._(this.host, this.port, this._knownHosts);

  final String host;
  final int port;
  final SSHKnownHosts _knownHosts;

  /// Set when [verify] has refused the server's key.
  SshHostKeyProblem? get problem => _problem;
  SshHostKeyProblem? _problem;

  /// Asks the server for a key of the type that is saved, so a server with
  /// keys of several types is not reported as changed.
  SSHAlgorithms get algorithms =>
      SSHAlgorithms(hostkey: _knownHosts.hostKeyAlgorithms(host, port: port));

  /// The `onVerifyHostKeyBlob` callback: true only for a saved key. It never
  /// waits for the user; the connection is closed before authentication and
  /// [problem] carries the key to show.
  bool verify(String type, Uint8List fingerprint, Uint8List hostKey) {
    final status = _knownHosts.verify(host, hostKey, port: port);
    if (status == SSHKnownHostStatus.known) return true;

    final presented = utf8.decode(fingerprint, allowMalformed: true);
    final keyType = _keyTypeOf(hostKey) ?? type;
    _problem = status == SSHKnownHostStatus.unknown
        ? SshHostKeyUnknown(
            host: host,
            port: port,
            keyType: keyType,
            fingerprint: presented,
            hostKey: hostKey,
          )
        : SshHostKeyChanged(
            host: host,
            port: port,
            keyType: keyType,
            fingerprint: presented,
            savedFingerprints: [
              for (final entry in _knownHosts.entries)
                if (entry.marker == null && entry.matches(host, port: port))
                  _fingerprintOf(entry.hostKey),
            ],
          );
    return false;
  }

  /// The key type in [hostKey]; the name passed to [verify] is the negotiated
  /// signature algorithm, which differs for RSA keys.
  static String? _keyTypeOf(Uint8List hostKey) {
    try {
      return SSHHostKey.getType(hostKey);
    } on Object {
      return null;
    }
  }

  static String _fingerprintOf(Uint8List hostKey) {
    final digest = base64.encode(sha256.convert(hostKey).bytes);
    return 'SHA256:${digest.replaceAll('=', '')}';
  }
}
