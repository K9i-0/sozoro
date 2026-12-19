import 'dart:math' as math;
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../core/logger.dart';
import 'database_service.dart';
import 'file_index_codec.dart';

/// Persisted snapshot of a Bridge project's visible file index.
class CachedFileIndex {
  CachedFileIndex({
    required this.bridgeId,
    required this.projectPath,
    required this.revision,
    required this.files,
    this.totalFiles,
    this.truncated = false,
    required this.updatedAt,
  });

  final String bridgeId;
  final String projectPath;
  final String revision;

  /// Raw visible file paths (and submodule entries ending with `/`) from the
  /// Bridge, kept in deterministic code-unit order for delta application.
  final List<String> files;
  final int? totalFiles;
  final bool truncated;
  final DateTime updatedAt;

  List<String>? _expandedFiles;

  /// Raw files plus derived parent directory candidates ending with `/`.
  List<String> get expandedFiles =>
      _expandedFiles ??= expandDirectoryCandidates(files);
}

/// Usage statistics for a single mentioned file path within a project scope.
class FileFrecencyEntry {
  const FileFrecencyEntry({
    required this.filePath,
    required this.useCount,
    required this.lastUsedAt,
  });

  final String filePath;
  final int useCount;
  final DateTime lastUsedAt;
}

int _compareCodeUnits(String a, String b) => a.compareTo(b);

/// Applies a Bridge `delta` update to [currentFiles], returning a deduplicated
/// list sorted by deterministic UTF-16 code-unit order.
List<String> applyFileIndexDelta(
  List<String> currentFiles, {
  required List<String> added,
  required List<String> removed,
}) {
  if (added.isEmpty && removed.isEmpty) {
    return List<String>.unmodifiable(currentFiles);
  }
  final removedSet = removed.isEmpty ? const <String>{} : removed.toSet();
  final merged = <String>{
    for (final path in currentFiles)
      if (!removedSet.contains(path)) path,
    ...added,
  };
  final sorted = merged.toList(growable: false)..sort(_compareCodeUnits);
  return sorted;
}

/// Adds parent directory candidates (with trailing `/`) while preserving any
/// submodule entries that already end with `/`.
List<String> expandDirectoryCandidates(List<String> files) {
  if (files.isEmpty) return const [];
  final result = <String>{};
  final seenDirs = <String>{};
  for (final file in files) {
    if (file.isEmpty) continue;
    result.add(file);
    var trimmed = file.endsWith('/')
        ? file.substring(0, file.length - 1)
        : file;
    var slash = trimmed.lastIndexOf('/');
    while (slash > 0) {
      final dir = '${trimmed.substring(0, slash)}/';
      if (!seenDirs.add(dir)) break;
      result.add(dir);
      trimmed = trimmed.substring(0, slash);
      slash = trimmed.lastIndexOf('/');
    }
  }
  final sorted = result.toList(growable: false)..sort(_compareCodeUnits);
  return sorted;
}

/// Computes a decaying frecency score with a 7-day half-life.
double computeFrecencyScore(FileFrecencyEntry entry, DateTime now) {
  final ageMs = now.difference(entry.lastUsedAt).inMilliseconds;
  final ageDays = ageMs <= 0 ? 0.0 : ageMs / Duration.millisecondsPerDay;
  return (entry.useCount * math.pow(0.5, ageDays / 7.0)).toDouble();
}

/// Manages in-memory and SQLite-backed file index snapshots and mention
/// frecency rankings scoped by `(bridgeId, projectPath)`.
class FileIndexCacheService {
  FileIndexCacheService(this._dbService, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  static const int maxFrecencyRowsPerScope = 500;

  final DatabaseService _dbService;
  final DateTime Function() _clock;
  final Map<(String, String), CachedFileIndex> _indexCache = {};
  final Map<(String, String), List<FileFrecencyEntry>> _frecencyCache = {};

  /// Returns the cached index synchronously if already loaded into memory.
  CachedFileIndex? getCachedIndexSync(String bridgeId, String projectPath) =>
      _indexCache[(bridgeId, projectPath)];

  /// Loads the persisted file index snapshot for `(bridgeId, projectPath)`,
  /// populating the in-memory cache when found.
  Future<CachedFileIndex?> loadIndex(
    String bridgeId,
    String projectPath,
  ) async {
    final key = (bridgeId, projectPath);
    final cached = _indexCache[key];
    if (cached != null) return cached;

    try {
      final db = await _dbService.database;
      if (db == null) return null;
      final rows = await db.query(
        'file_index_cache',
        where: 'bridge_id = ? AND project_path = ?',
        whereArgs: [bridgeId, projectPath],
        limit: 1,
      );
      if (rows.isEmpty) return null;
      final row = rows.first;
      final blob = row['files_gzip'];
      if (blob is! Uint8List && blob is! List<int>) return null;
      final bytes = blob is Uint8List
          ? blob
          : Uint8List.fromList(blob as List<int>);
      final files = decodeFileIndexPaths(bytes);
      final entry = CachedFileIndex(
        bridgeId: bridgeId,
        projectPath: projectPath,
        revision: row['revision'] as String? ?? '',
        files: files,
        totalFiles: row['total_files'] as int?,
        truncated: (row['truncated'] as int? ?? 0) != 0,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(
          row['updated_at'] as int? ?? 0,
        ),
      );
      _indexCache[key] = entry;
      return entry;
    } catch (e) {
      logger.warning('[FileIndexCacheService] loadIndex failed', e);
      return null;
    }
  }

  /// Stores a raw file index snapshot both in memory and in SQLite as a gzip
  /// BLOB.
  Future<void> saveIndex({
    required String bridgeId,
    required String projectPath,
    required String revision,
    required List<String> files,
    int? totalFiles,
    bool truncated = false,
    DateTime? updatedAt,
  }) async {
    final effectiveUpdatedAt = updatedAt ?? _clock();
    final key = (bridgeId, projectPath);
    final entry = CachedFileIndex(
      bridgeId: bridgeId,
      projectPath: projectPath,
      revision: revision,
      files: files,
      totalFiles: totalFiles,
      truncated: truncated,
      updatedAt: effectiveUpdatedAt,
    );
    _indexCache[key] = entry;

    try {
      final db = await _dbService.database;
      if (db == null) return;
      final gzipBytes = encodeFileIndexPaths(files);
      await db.insert('file_index_cache', {
        'bridge_id': bridgeId,
        'project_path': projectPath,
        'revision': revision,
        'files_gzip': gzipBytes,
        'file_count': files.length,
        'total_files': totalFiles,
        'truncated': truncated ? 1 : 0,
        'updated_at': effectiveUpdatedAt.millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (e) {
      logger.warning('[FileIndexCacheService] saveIndex failed', e);
    }
  }

  /// Loads frecency rows for `(bridgeId, projectPath)` into memory.
  Future<List<FileFrecencyEntry>> loadFrecency(
    String bridgeId,
    String projectPath,
  ) async {
    final key = (bridgeId, projectPath);
    try {
      final db = await _dbService.database;
      if (db == null) return _frecencyCache[key] ?? const [];
      final rows = await db.query(
        'file_mention_frecency',
        where: 'bridge_id = ? AND project_path = ?',
        whereArgs: [bridgeId, projectPath],
        orderBy: 'last_used_at DESC, use_count DESC, file_path ASC',
        limit: maxFrecencyRowsPerScope,
      );
      final entries = [
        for (final row in rows)
          FileFrecencyEntry(
            filePath: row['file_path'] as String,
            useCount: row['use_count'] as int? ?? 1,
            lastUsedAt: DateTime.fromMillisecondsSinceEpoch(
              row['last_used_at'] as int? ?? 0,
            ),
          ),
      ];
      _frecencyCache[key] = entries;
      return entries;
    } catch (e) {
      logger.warning('[FileIndexCacheService] loadFrecency failed', e);
      return _frecencyCache[key] ?? const [];
    }
  }

  /// Returns decaying frecency scores from the in-memory cache synchronously.
  Map<String, double> getFrecencyScoresSync(
    String bridgeId,
    String projectPath, {
    DateTime? now,
  }) {
    final entries = _frecencyCache[(bridgeId, projectPath)];
    if (entries == null || entries.isEmpty) return const {};
    final effectiveNow = now ?? _clock();
    return {
      for (final entry in entries)
        entry.filePath: computeFrecencyScore(entry, effectiveNow),
    };
  }

  /// Records a selected `@`-mention and prunes entries beyond
  /// [maxFrecencyRowsPerScope] for `(bridgeId, projectPath)`.
  Future<void> recordMention(
    String bridgeId,
    String projectPath,
    String filePath, {
    DateTime? now,
  }) async {
    if (filePath.isEmpty) return;
    final effectiveNow = now ?? _clock();
    final key = (bridgeId, projectPath);
    final hadLoadedCache = _frecencyCache.containsKey(key);
    if (hadLoadedCache) {
      _upsertFrecencyInMemory(key, filePath, effectiveNow);
    }

    try {
      final db = await _dbService.database;
      if (db == null) {
        if (!hadLoadedCache) {
          _upsertFrecencyInMemory(key, filePath, effectiveNow);
        }
        return;
      }
      final nowMs = effectiveNow.millisecondsSinceEpoch;
      await db.transaction((txn) async {
        await txn.rawInsert(
          '''
          INSERT INTO file_mention_frecency (
            bridge_id, project_path, file_path, use_count, last_used_at
          ) VALUES (?, ?, ?, 1, ?)
          ON CONFLICT(bridge_id, project_path, file_path) DO UPDATE SET
            use_count = use_count + 1,
            last_used_at = excluded.last_used_at
          ''',
          [bridgeId, projectPath, filePath, nowMs],
        );
        await txn.rawDelete(
          '''
          DELETE FROM file_mention_frecency
          WHERE bridge_id = ? AND project_path = ?
            AND file_path NOT IN (
              SELECT file_path FROM file_mention_frecency
              WHERE bridge_id = ? AND project_path = ?
              ORDER BY last_used_at DESC, use_count DESC, file_path ASC
              LIMIT ?
            )
          ''',
          [
            bridgeId,
            projectPath,
            bridgeId,
            projectPath,
            maxFrecencyRowsPerScope,
          ],
        );
      });
      if (!hadLoadedCache) {
        await loadFrecency(bridgeId, projectPath);
      }
    } catch (e) {
      logger.warning('[FileIndexCacheService] recordMention failed', e);
      if (!hadLoadedCache) {
        _upsertFrecencyInMemory(key, filePath, effectiveNow);
      }
    }
  }

  void _upsertFrecencyInMemory(
    (String, String) key,
    String filePath,
    DateTime effectiveNow,
  ) {
    final current = List<FileFrecencyEntry>.of(
      _frecencyCache[key] ?? const <FileFrecencyEntry>[],
    );
    final existingIdx = current.indexWhere((e) => e.filePath == filePath);
    if (existingIdx >= 0) {
      final existing = current.removeAt(existingIdx);
      current.insert(
        0,
        FileFrecencyEntry(
          filePath: filePath,
          useCount: existing.useCount + 1,
          lastUsedAt: effectiveNow,
        ),
      );
    } else {
      current.insert(
        0,
        FileFrecencyEntry(
          filePath: filePath,
          useCount: 1,
          lastUsedAt: effectiveNow,
        ),
      );
    }
    current.sort((a, b) {
      final byTime = b.lastUsedAt.compareTo(a.lastUsedAt);
      if (byTime != 0) return byTime;
      final byCount = b.useCount.compareTo(a.useCount);
      if (byCount != 0) return byCount;
      return a.filePath.compareTo(b.filePath);
    });
    if (current.length > maxFrecencyRowsPerScope) {
      current.removeRange(maxFrecencyRowsPerScope, current.length);
    }
    _frecencyCache[key] = current;
  }
}
