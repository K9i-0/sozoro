import 'dart:convert';
import 'dart:typed_data' show BytesBuilder;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../services/image_disk_cache.dart';
import 'bot_client.dart';
import 'bot_models.dart';

typedef _Key = (String?, String, String, String?);

/// Completed artwork survives transport resets. Pending reads belong to one
/// connection and must never send a delayed request to its successor.
class BotArtworkCache {
  BotArtworkCache({this.disk = const ImageDiskCache()});

  final ImageDiskCache disk;
  final _ready = <_Key, BotArtwork>{};
  final _pending = <_Key, Future<BotArtwork>>{};

  _Key _key(String? bridge, BotProfile bot) =>
      (bridge, bot.id, bot.icon!, bot.iconKind);

  void disconnect() => _pending.clear();

  void retain(String? bridge, List<BotProfile> bots) {
    final current = {
      for (final bot in bots)
        if (bot.icon != null) _key(bridge, bot),
    };
    _ready.removeWhere((key, _) => !current.contains(key));
    _pending.removeWhere((key, _) => !current.contains(key));
  }

  Future<BotArtwork> load(
    String? bridge,
    BotProfile bot,
    Future<BotJson> Function() fetch,
  ) {
    final key = _key(bridge, bot);
    final cached = _ready[key];
    if (cached != null) return SynchronousFuture(cached);
    return _pending.putIfAbsent(key, () {
      late final Future<BotArtwork> request;
      bool current() => identical(_pending[key], request);
      request = _read(key, fetch, current)
          .then((art) {
            if (!current()) throw const BotException('disconnected');
            _ready[key] = art;
            return art;
          })
          .whenComplete(() {
            if (current()) _pending.remove(key);
          });
      return request;
    });
  }

  Future<BotArtwork> _read(
    _Key key,
    Future<BotJson> Function() fetch,
    bool Function() current,
  ) async {
    final (bridge, id, revision, kind) = key;
    // Keep one file per Bot. A revision mismatch replaces the previous file.
    final diskKey = jsonEncode(['bot_icon', bridge, id]);
    // Bridge icons.ts hashes kind followed by the original file bytes.
    final persistent =
        bridge != null &&
        (kind == 'pet' || kind == 'image') &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(revision);
    if (persistent) {
      final bytes = await disk.read(diskKey, maxAge: const Duration(days: 30));
      if (!current()) throw const BotException('disconnected');
      if (bytes != null) {
        final checked = await _verify(bytes, kind!, revision);
        if (checked != null) {
          return BotArtwork(checked, animated: kind == 'pet');
        }
        if (!current()) throw const BotException('disconnected');
      }
    }
    final data = await fetch();
    if (!current()) throw const BotException('disconnected');
    if (data['revision'] != revision ||
        (kind != null && data['kind'] != kind)) {
      throw const BotException('invalid_icon');
    }
    final encoded = data['data'] as String;
    final bytes = persistent
        ? await _verify(encoded, kind!, revision)
        : base64Decode(encoded);
    if (!current()) throw const BotException('disconnected');
    if (bytes == null || bytes.isEmpty) {
      throw const BotException('invalid_icon');
    }
    if (persistent) await disk.write(diskKey, bytes);
    return BotArtwork(bytes, animated: data['kind'] == 'pet');
  }

  // Pet sheets can be several MiB. Decode and hash large payloads off the UI isolate.
  static Future<Uint8List?> _verify(
    Object source,
    String kind,
    String revision,
  ) async {
    final size = source is String
        ? source.length
        : (source as Uint8List).length;
    final args = (source, kind, revision);
    return size >= 128 * 1024
        ? compute(_checkedBytes, args)
        : _checkedBytes(args);
  }

  static Uint8List? _checkedBytes((Object, String, String) args) {
    final (source, kind, revision) = args;
    final bytes = source is String ? base64Decode(source) : source as Uint8List;
    final input = BytesBuilder(copy: false)
      ..add(utf8.encode(kind))
      ..add(bytes);
    return sha256.convert(input.takeBytes()).toString() == revision
        ? bytes
        : null;
  }
}
