import 'dart:convert';
import 'dart:io';

import 'package:ccpocket/models/messages.dart';
import 'package:ccpocket/services/bridge_service.dart';
import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/file_index_cache_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:web_socket/testing.dart';
import 'package:web_socket/web_socket.dart';
import 'package:web_socket_channel/adapter_web_socket_channel.dart';

class _SyncFixture {
  _SyncFixture({this.cache}) {
    bridge = BridgeService(
      fileIndexCache: cache,
      channelFactory: (_) {
        final (client, server) = fakes();
        peer = server;
        server.events.listen((event) {
          if (event is! TextDataReceived) return;
          final data = jsonDecode(event.text) as Map<String, dynamic>;
          sent.add(data);
        });
        return AdapterWebSocketChannel(client);
      },
    );
  }

  final FileIndexCacheService? cache;
  late final BridgeService bridge;
  late WebSocket peer;
  final sent = <Map<String, dynamic>>[];

  void announce({
    required String bridgeId,
    bool supportsFileIndexSync = true,
    bool supportsCorrelation = true,
  }) {
    peer.sendText(
      jsonEncode({
        'type': 'session_list',
        'sessions': <Object>[],
        'bridgeInstanceId': bridgeId,
        'protocolVersion': 1,
        'minimumProtocolVersion': 1,
        'protocolCapabilities': [
          if (supportsCorrelation) 'project_request_correlation_v1',
          if (supportsFileIndexSync) 'file_index_sync_v1',
        ],
      }),
    );
  }

  void sendJson(Map<String, dynamic> payload) {
    peer.sendText(jsonEncode(payload));
  }

  Future<void> flush() async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  void dispose() {
    bridge.dispose();
  }
}

class _EvictingFileIndexCache extends FileIndexCacheService {
  _EvictingFileIndexCache(super.dbService);

  bool evicted = false;
  int saveIndexCalls = 0;

  @override
  CachedFileIndex? getCachedIndexSync(String bridgeId, String projectPath) {
    if (evicted) return null;
    return super.getCachedIndexSync(bridgeId, projectPath);
  }

  @override
  Future<void> saveIndex({
    required String bridgeId,
    required String projectPath,
    required String revision,
    required List<String> files,
    int? totalFiles,
    bool truncated = false,
    DateTime? updatedAt,
  }) {
    saveIndexCalls++;
    return super.saveIndex(
      bridgeId: bridgeId,
      projectPath: projectPath,
      revision: revision,
      files: files,
      totalFiles: totalFiles,
      truncated: truncated,
      updatedAt: updatedAt,
    );
  }
}

void main() {
  late Directory tempDir;
  late String? previousDbPath;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bridge_sync_test_');
    previousDbPath = await databaseFactoryFfi.getDatabasesPath();
    await databaseFactoryFfi.setDatabasesPath(tempDir.path);
  });

  tearDown(() async {
    if (previousDbPath != null) {
      await databaseFactoryFfi.setDatabasesPath(previousDbPath!);
    }
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('performs full, unchanged, and delta sync with dir expansion', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = FileIndexCacheService(dbService);
    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);

    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final req1 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['type'], 'sync_file_index');
    expect(f.sent.last['knownRevision'], isNull);

    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req1,
      'mode': 'full',
      'revision': 'rev-1',
      'files': ['characters/Sobaya.jpg', 'lib/main.dart'],
      'totalFiles': 2,
      'truncated': false,
    });
    await f.flush();

    expect(f.bridge.currentFileListForProject('/repo'), [
      'characters/',
      'characters/Sobaya.jpg',
      'lib/',
      'lib/main.dart',
    ]);
    expect(cache.getCachedIndexSync('bridge-a', '/repo')?.revision, 'rev-1');

    // Unchanged sync sends knownRevision and retains files.
    final req2 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['type'], 'sync_file_index');
    expect(f.sent.last['knownRevision'], 'rev-1');

    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req2,
      'mode': 'unchanged',
      'revision': 'rev-1',
      'totalFiles': 2,
      'truncated': false,
    });
    await f.flush();

    expect(f.bridge.currentFileListForProject('/repo'), [
      'characters/',
      'characters/Sobaya.jpg',
      'lib/',
      'lib/main.dart',
    ]);

    // Delta sync applies added/removed and persists new revision.
    final req3 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['knownRevision'], 'rev-1');

    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req3,
      'mode': 'delta',
      'revision': 'rev-2',
      'added': ['docs/readme.md'],
      'removed': ['lib/main.dart'],
      'totalFiles': 2,
      'truncated': true,
    });
    await f.flush();

    expect(f.bridge.currentFileListForProject('/repo'), [
      'characters/',
      'characters/Sobaya.jpg',
      'docs/',
      'docs/readme.md',
    ]);
    expect(f.bridge.isFileListTruncatedForProject('/repo'), isTrue);
    expect(cache.getCachedIndexSync('bridge-a', '/repo')?.revision, 'rev-2');
    expect(cache.getCachedIndexSync('bridge-a', '/repo')?.files, [
      'characters/Sobaya.jpg',
      'docs/readme.md',
    ]);
  });

  test('retries full sync once if unchanged arrives without base', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = _EvictingFileIndexCache(dbService);
    await cache.saveIndex(
      bridgeId: 'bridge-a',
      projectPath: '/repo',
      revision: 'rev-old',
      files: const ['stale.dart'],
    );
    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);

    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final req1 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['knownRevision'], 'rev-old');

    // Simulate cache eviction between request send and response arrival.
    cache.evicted = true;

    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req1,
      'mode': 'unchanged',
      'revision': 'rev-old',
    });
    await f.flush();

    final retry = f.sent.last;
    expect(retry['type'], 'sync_file_index');
    expect(retry['knownRevision'], isNull);
    expect(retry['requestId'], isNot(req1));

    // If a second unchanged arrives with no knownRevision sent, do not loop.
    final countBeforeSecondUnchanged = f.sent.length;
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': retry['requestId'],
      'mode': 'unchanged',
      'revision': 'rev-old',
    });
    await f.flush();
    expect(f.sent.length, countBeforeSecondUnchanged);

    // A full recovery request succeeds cleanly.
    final req2 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req2,
      'mode': 'full',
      'revision': 'rev-new',
      'files': ['recovered.dart'],
      'totalFiles': 1,
    });
    await f.flush();

    expect(f.bridge.currentFileListForProject('/repo'), ['recovered.dart']);
  });

  test('falls back to legacy list_files without capability', () async {
    final f = _SyncFixture();
    addTearDown(f.dispose);

    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-legacy', supportsFileIndexSync: false);
    await f.flush();

    f.bridge.requestProjectFileList('/repo');
    await f.flush();

    expect(f.sent.last['type'], 'list_files');
  });

  test('warms offline cache at epoch -1 without leaking to live API', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = FileIndexCacheService(dbService);
    await cache.saveIndex(
      bridgeId: 'bridge-a',
      projectPath: '/repo',
      revision: 'rev-1',
      files: const ['characters/Sobaya.jpg'],
      totalFiles: 1,
    );

    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);
    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final emitted = <FileListMessage>[];
    final sub = f.bridge
        .fileListMessagesForProject('/repo')
        .listen(emitted.add);
    addTearDown(sub.cancel);

    await f.bridge.warmFileListCache('/repo');
    await f.flush();

    expect(f.bridge.fileListForProject('/repo'), [
      'characters/',
      'characters/Sobaya.jpg',
    ]);
    expect(f.bridge.isFileListUnverifiedCacheForProject('/repo'), isTrue);
    expect(f.bridge.currentFileListForProject('/repo'), isEmpty);
    expect(emitted, isNotEmpty);

    // After a live unchanged response, currentFileListForProject becomes valid.
    final req = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['knownRevision'], 'rev-1');

    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req,
      'mode': 'unchanged',
      'revision': 'rev-1',
      'totalFiles': 1,
    });
    await f.flush();

    expect(f.bridge.isFileListUnverifiedCacheForProject('/repo'), isFalse);
    expect(f.bridge.currentFileListForProject('/repo'), [
      'characters/',
      'characters/Sobaya.jpg',
    ]);
  });

  test('isolates revisions across different bridges on same URL', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = FileIndexCacheService(dbService);
    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);

    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final req1 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req1,
      'mode': 'full',
      'revision': 'rev-a1',
      'files': ['a.dart'],
      'totalFiles': 1,
    });
    await f.flush();

    // Reconnect to the same URL but a different bridgeInstanceId.
    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-b');
    await f.flush();

    f.bridge.requestProjectFileList('/repo');
    await f.flush();

    expect(f.sent.last['type'], 'sync_file_index');
    expect(f.sent.last['knownRevision'], isNull);
  });

  test('warms cache again after switching bridges clears scope', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = FileIndexCacheService(dbService);
    await cache.saveIndex(
      bridgeId: 'bridge-b',
      projectPath: '/repo',
      revision: 'rev-b1',
      files: const ['b_cached.dart'],
      totalFiles: 1,
    );

    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);
    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final req1 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req1,
      'mode': 'full',
      'revision': 'rev-a1',
      'files': ['a_live.dart'],
      'totalFiles': 1,
    });
    await f.flush();
    expect(f.bridge.currentFileListForProject('/repo'), ['a_live.dart']);

    // Switch to another bridge URL; epoch must reset so warmFileListCache works.
    f.bridge.connect('ws://127.0.0.1:8767');
    f.announce(bridgeId: 'bridge-b');
    await f.flush();

    await f.bridge.warmFileListCache('/repo');
    await f.flush();
    expect(f.bridge.fileListForProject('/repo'), ['b_cached.dart']);
    expect(f.bridge.isFileListUnverifiedCacheForProject('/repo'), isTrue);
    expect(f.bridge.currentFileListForProject('/repo'), isEmpty);
  });

  test('skips redundant saveIndex on unchanged and clears stale revision on full without revision', () async {
    final dbService = DatabaseService(
      databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
    );
    addTearDown(dbService.close);
    final cache = _EvictingFileIndexCache(dbService);
    final f = _SyncFixture(cache: cache);
    addTearDown(f.dispose);

    f.bridge.connect('ws://127.0.0.1:8766');
    f.announce(bridgeId: 'bridge-a');
    await f.flush();

    final req1 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req1,
      'mode': 'full',
      'revision': 'rev-1',
      'files': ['one.dart'],
      'totalFiles': 1,
      'truncated': false,
    });
    await f.flush();
    expect(cache.saveIndexCalls, 1);

    final req2 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req2,
      'mode': 'unchanged',
      'revision': 'rev-1',
      'totalFiles': 1,
      'truncated': false,
    });
    await f.flush();
    expect(cache.saveIndexCalls, 1);

    final req3 = f.bridge.requestProjectFileList('/repo');
    await f.flush();
    f.sendJson({
      'type': 'file_index_sync',
      'projectPath': '/repo',
      'requestId': req3,
      'mode': 'full',
      'files': ['two.dart'],
      'totalFiles': 1,
    });
    await f.flush();
    expect(f.bridge.currentFileListForProject('/repo'), ['two.dart']);
    expect(cache.saveIndexCalls, 1);

    // Next request must not reuse rev-1 from in-memory raw index.
    cache.evicted = true;
    f.bridge.requestProjectFileList('/repo');
    await f.flush();
    expect(f.sent.last['type'], 'sync_file_index');
    expect(f.sent.last['knownRevision'], isNull);
  });
}
