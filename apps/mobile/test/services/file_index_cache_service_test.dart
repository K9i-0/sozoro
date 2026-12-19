import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ccpocket/services/database_service.dart';
import 'package:ccpocket/services/file_index_cache_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory tempDir;
  late String? previousDbPath;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('file_index_cache_test_');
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

  Future<List<String>> tableNames(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    return [for (final row in rows) row['name'] as String];
  }

  group('DatabaseService schema v4 migration', () {
    test('upgrades v3 database to v4 with cache and frecency tables', () async {
      final dbPath = p.join(tempDir.path, 'ccpocket.db');
      final v3 = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 3,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE prompt_history_cache (
                id TEXT NOT NULL,
                bridge_id TEXT NOT NULL,
                project_id TEXT,
                project_name TEXT,
                PRIMARY KEY (id, bridge_id)
              )
            ''');
          },
        ),
      );
      await v3.close();

      final service = DatabaseService(
        databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
      );
      addTearDown(service.close);
      final db = (await service.database)!;

      final tables = await tableNames(db);
      expect(tables, contains('file_index_cache'));
      expect(tables, contains('file_mention_frecency'));
      final indexes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index'",
      );
      expect(
        indexes.map((r) => r['name']),
        contains('idx_file_mention_frecency_scope'),
      );
    });

    test('upgrades v1 database to v4 creating all newer tables', () async {
      final dbPath = p.join(tempDir.path, 'ccpocket.db');
      final v1 = await databaseFactoryFfi.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
              CREATE TABLE prompt_history (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                text TEXT NOT NULL
              )
            ''');
          },
        ),
      );
      await v1.close();

      final service = DatabaseService(
        databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
      );
      addTearDown(service.close);
      final db = (await service.database)!;

      final tables = await tableNames(db);
      expect(tables, contains('prompt_history_cache'));
      expect(tables, contains('file_index_cache'));
      expect(tables, contains('file_mention_frecency'));
    });
  });

  group('pure helpers', () {
    test('applyFileIndexDelta merges, removes, deduplicates, and sorts', () {
      final result = applyFileIndexDelta(
        const ['b.dart', 'a.dart', 'c.dart'],
        added: const ['d.dart', 'a.dart', 'B.dart'],
        removed: const ['c.dart'],
      );

      expect(result, ['B.dart', 'a.dart', 'b.dart', 'd.dart']);
    });

    test('expandDirectoryCandidates adds nested parents and submodules', () {
      final expanded = expandDirectoryCandidates(const [
        'apps/mobile/lib/main.dart',
        'vendor/sub/',
      ]);

      expect(expanded, [
        'apps/',
        'apps/mobile/',
        'apps/mobile/lib/',
        'apps/mobile/lib/main.dart',
        'vendor/',
        'vendor/sub/',
      ]);
    });

    test('computeFrecencyScore decays with 7-day half-life and clamps age', () {
      final now = DateTime.utc(2026, 12, 19);
      final fresh = FileFrecencyEntry(
        filePath: 'a.dart',
        useCount: 4,
        lastUsedAt: now,
      );
      final future = FileFrecencyEntry(
        filePath: 'a.dart',
        useCount: 4,
        lastUsedAt: now.add(const Duration(days: 2)),
      );
      final weekOld = FileFrecencyEntry(
        filePath: 'a.dart',
        useCount: 4,
        lastUsedAt: now.subtract(const Duration(days: 7)),
      );

      expect(computeFrecencyScore(fresh, now), closeTo(4.0, 1e-9));
      expect(computeFrecencyScore(future, now), closeTo(4.0, 1e-9));
      expect(computeFrecencyScore(weekOld, now), closeTo(2.0, 1e-9));
    });
  });

  group('FileIndexCacheService', () {
    test('roundtrips 10,000+ paths via gzip BLOB', () async {
      final dbService = DatabaseService(
        databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
      );
      addTearDown(dbService.close);
      final cache = FileIndexCacheService(dbService);
      final files = List<String>.generate(
        10500,
        (i) => 'modules/section_${i ~/ 100}/component_$i.dart',
      );

      await cache.saveIndex(
        bridgeId: 'bridge-a',
        projectPath: '/repo',
        revision: 'rev-1',
        files: files,
        totalFiles: files.length,
      );

      final db = (await dbService.database)!;
      final rows = await db.query('file_index_cache');
      expect(rows, hasLength(1));
      final blob = rows.single['files_gzip'] as Uint8List;
      final rawLen = utf8.encode(files.join('\n')).length;
      expect(blob.length, lessThan(rawLen ~/ 3));

      // Load via a fresh cache instance so SQLite decoding is exercised.
      final freshCache = FileIndexCacheService(dbService);
      final loaded = await freshCache.loadIndex('bridge-a', '/repo');
      expect(loaded, isNotNull);
      expect(loaded!.revision, 'rev-1');
      expect(loaded.files, files);
      expect(loaded.totalFiles, files.length);
      expect(loaded.truncated, isFalse);
      expect(loaded.expandedFiles, contains('modules/section_0/'));
    });

    test('records frecency, increments counts, and prunes over 500', () async {
      var clockNow = DateTime.utc(2026, 12, 19);
      final dbService = DatabaseService(
        databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
      );
      addTearDown(dbService.close);
      final cache = FileIndexCacheService(dbService, clock: () => clockNow);

      await cache.recordMention('b1', '/repo', 'characters/Sobaya.jpg');
      clockNow = clockNow.add(const Duration(minutes: 1));
      await cache.recordMention('b1', '/repo', 'characters/Sobaya.jpg');

      final scores = cache.getFrecencyScoresSync('b1', '/repo');
      expect(scores['characters/Sobaya.jpg'], closeTo(2.0, 0.01));

      for (var i = 0; i < 510; i++) {
        clockNow = clockNow.add(const Duration(seconds: 1));
        await cache.recordMention('b1', '/repo', 'file_$i.dart');
      }

      final db = (await dbService.database)!;
      final countResult = await db.rawQuery(
        'SELECT COUNT(*) AS cnt FROM file_mention_frecency',
      );
      expect(countResult.single['cnt'], 500);

      final reloaded = await FileIndexCacheService(dbService)
          .loadFrecency('b1', '/repo');
      expect(reloaded, hasLength(500));
      expect(reloaded.first.filePath, 'file_509.dart');
    });

    test('roundtrips filenames containing newline via NUL delimiter', () async {
      final dbService = DatabaseService(
        databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
      );
      addTearDown(dbService.close);
      final cache = FileIndexCacheService(dbService);
      final files = ['dir/line1\nline2.txt', 'characters/Sobaya.jpg'];

      await cache.saveIndex(
        bridgeId: 'bridge-a',
        projectPath: '/repo',
        revision: 'rev-nl',
        files: files,
        totalFiles: files.length,
      );

      final loaded = await FileIndexCacheService(dbService)
          .loadIndex('bridge-a', '/repo');
      expect(loaded?.files, files);
    });

    test(
      'recordMention before loadFrecency preserves persisted rows',
      () async {
        var clockNow = DateTime.utc(2026, 12, 19);
        final dbService = DatabaseService(
          databasePathOverride: p.join(tempDir.path, 'ccpocket.db'),
        );
        addTearDown(dbService.close);
        final writer = FileIndexCacheService(dbService, clock: () => clockNow);
        await writer.recordMention('b1', '/repo', 'first.dart');

        // New cache instance has not called loadFrecency yet.
        clockNow = clockNow.add(const Duration(minutes: 1));
        final fresh = FileIndexCacheService(dbService, clock: () => clockNow);
        await fresh.recordMention('b1', '/repo', 'second.dart');

        final scores = fresh.getFrecencyScoresSync('b1', '/repo');
        expect(scores.keys, containsAll(['first.dart', 'second.dart']));
        expect(scores['first.dart'], greaterThan(0));
        expect(scores['second.dart'], greaterThan(0));
      },
    );
  });
}
