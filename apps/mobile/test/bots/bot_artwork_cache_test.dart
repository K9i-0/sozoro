import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/features/bots/bot_artwork_cache.dart';
import 'package:ccpocket/features/bots/bot_client.dart';
import 'package:ccpocket/features/bots/bot_models.dart';
import 'package:ccpocket/services/image_disk_cache.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

BotProfile profile(String revision, {String kind = 'image'}) => BotProfile({
  'id': 'a',
  'name': 'Mugi',
  'version': 1,
  'provider': 'codex',
  'icon': {'revision': revision, 'kind': kind},
});

BotJson response(String revision, int byte, {String kind = 'image'}) => {
  'revision': revision,
  'kind': kind,
  'data': base64Encode([byte]),
};

void main() {
  test(
    'deduplicates requests and returns a synchronous hit after reconnect',
    () async {
      final cache = BotArtworkCache();
      final bot = profile('v1');
      var calls = 0;
      Future<BotJson> fetch() async => response('v1', ++calls);
      final first = cache.load('bridge', bot, fetch);
      expect(cache.load('bridge', bot, fetch), same(first));
      final image = await first;
      cache.disconnect();
      cache.retain('bridge', [profile('v1')]);
      BotArtwork? immediate;
      cache.load('bridge', bot, fetch).then((value) => immediate = value);
      expect(immediate, same(image));
      expect(calls, 1);
      final changed = await cache.load(
        'bridge',
        profile('v2'),
        () async => response('v2', 9),
      );
      expect(changed.bytes, [9]);
      cache.retain('bridge', []);
      expect((await cache.load('bridge', bot, fetch)).bytes, [2]);
      expect((await cache.load('other', bot, fetch)).bytes, [3]);
    },
  );

  test(
    'old completion cannot replace or evict the next pending load',
    () async {
      final cache = BotArtworkCache();
      final bot = profile('v1');
      final old = Completer<BotJson>();
      final next = Completer<BotJson>();
      final stale = cache.load('bridge', bot, () => old.future);
      cache.disconnect();
      final fresh = cache.load('bridge', bot, () => next.future);
      old.complete(response('v1', 1));
      await expectLater(stale, throwsA(isA<BotException>()));
      expect(cache.load('bridge', bot, () => fail('duplicate')), same(fresh));
      next.complete(response('v1', 2));
      expect((await fresh).bytes, [2]);
    },
  );

  test('rejects stale revisions and permits retry', () async {
    final cache = BotArtworkCache();
    final bot = profile('v2');
    await expectLater(
      cache.load('b', bot, () async => response('v1', 1)),
      throwsA(isA<BotException>()),
    );
    expect((await cache.load('b', bot, () async => response('v2', 2))).bytes, [
      2,
    ]);
  });

  test('a fresh cache restores pet bytes, verifies corruption and isolates bridges', () async {
    final dir = await Directory.systemTemp.createTemp();
    addTearDown(() => dir.delete(recursive: true));
    final disk = ImageDiskCache(directoryPath: dir.path);
    final rev = sha256.convert([...utf8.encode('pet'), 7]).toString();
    final bot = profile(rev, kind: 'pet');
    var calls = 0;
    Future<BotArtwork> load(String bridge) =>
        BotArtworkCache(disk: disk).load(bridge, bot, () async {
          calls++;
          return response(rev, 7, kind: 'pet');
        });
    await load('one');
    expect((await load('one')).animated, isTrue);
    expect(calls, 1);
    await (dir.listSync().single as File).writeAsBytes([8]);
    expect((await load('one')).bytes, [7]);
    expect(calls, 2);
    await load('two');
    expect(calls, 3);
  });
  test(
    'large pet is verified off-thread and replaced by the new revision on disk',
    () async {
      final dir = await Directory.systemTemp.createTemp();
      addTearDown(() => dir.delete(recursive: true));
      final disk = ImageDiskCache(directoryPath: dir.path);
      final bytes = List.filled(160 * 1024, 5);
      final rev = sha256.convert([...utf8.encode('pet'), ...bytes]).toString();
      final bot = profile(rev, kind: 'pet');
      Future<BotArtwork> load() => BotArtworkCache(disk: disk).load(
        'bridge',
        bot,
        () async => {
          'kind': 'pet',
          'data': base64Encode(bytes),
          'revision': rev,
        },
      );
      await load();
      final cached = await BotArtworkCache(disk: disk)
          .load('bridge', bot, () => fail('should hit disk'));
      expect(cached.bytes.length, bytes.length);
      final updated = sha256.convert([...utf8.encode('image'), 2]).toString();
      final art = await BotArtworkCache(disk: disk)
          .load('bridge', profile(updated), () async => response(updated, 2));
      expect(art.animated, isFalse);
      expect(art.bytes, [2]);
      expect(dir.listSync(), hasLength(1));
    },
  );
}
