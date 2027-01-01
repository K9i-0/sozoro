import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/logger.dart';
import '../models/machine.dart';
import '../models/messages.dart';
import '../models/protocol_version.dart';
import '../utils/command_parser.dart';
import '../utils/network_endpoint.dart';
import '../utils/uuid_v4.dart';
import 'bridge_service.dart';
import 'database_service.dart';
import 'machine_manager_service.dart';
import 'pairing/bridge_key_proof.dart';
import 'ssh_bridge_tunnel_service.dart';

String _maxIso(String left, String right) =>
    left.compareTo(right) >= 0 ? left : right;

final _whitespacePattern = RegExp(r'\s+');

/// Sort order for prompt history queries.
enum PromptSortOrder {
  /// Most recently used first.
  recency,

  /// Most frequently used first.
  frequency,

  /// Favorites first, then by recency.
  favoritesFirst,
}

class PromptHistoryFilters {
  final bool selfOnly;
  final bool currentProjectOnly;
  final bool currentBridgeOnly;
  final bool favoritesOnly;
  final bool commandsOnly;

  const PromptHistoryFilters({
    this.selfOnly = false,
    this.currentProjectOnly = false,
    this.currentBridgeOnly = false,
    this.favoritesOnly = false,
    this.commandsOnly = false,
  });

  bool get hasActiveFilter =>
      selfOnly ||
      currentProjectOnly ||
      currentBridgeOnly ||
      favoritesOnly ||
      commandsOnly;

  int get activeCount =>
      (selfOnly ? 1 : 0) +
      (currentProjectOnly ? 1 : 0) +
      (currentBridgeOnly ? 1 : 0) +
      (favoritesOnly ? 1 : 0) +
      (commandsOnly ? 1 : 0);

  PromptHistoryFilters copyWith({
    bool? selfOnly,
    bool? currentProjectOnly,
    bool? currentBridgeOnly,
    bool? favoritesOnly,
    bool? commandsOnly,
  }) {
    return PromptHistoryFilters(
      selfOnly: selfOnly ?? this.selfOnly,
      currentProjectOnly: currentProjectOnly ?? this.currentProjectOnly,
      currentBridgeOnly: currentBridgeOnly ?? this.currentBridgeOnly,
      favoritesOnly: favoritesOnly ?? this.favoritesOnly,
      commandsOnly: commandsOnly ?? this.commandsOnly,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is PromptHistoryFilters &&
        other.selfOnly == selfOnly &&
        other.currentProjectOnly == currentProjectOnly &&
        other.currentBridgeOnly == currentBridgeOnly &&
        other.favoritesOnly == favoritesOnly &&
        other.commandsOnly == commandsOnly;
  }

  @override
  int get hashCode => Object.hash(
    selfOnly,
    currentProjectOnly,
    currentBridgeOnly,
    favoritesOnly,
    commandsOnly,
  );
}

/// Paginated query result returned by [PromptHistoryService.getPromptsPageSync].
class PromptHistoryPage {
  final List<PromptHistoryEntry> entries;
  final int totalCount;
  final bool hasMore;

  const PromptHistoryPage({
    required this.entries,
    required this.totalCount,
    required this.hasMore,
  });
}

/// Cache row identity that contributed to a displayed prompt history row.
class PromptHistorySource {
  final String id;
  final String bridgeId;

  const PromptHistorySource({required this.id, required this.bridgeId});
}

/// A single prompt history entry after app-side multi-Bridge merge.
class PromptHistoryEntry {
  final String id;
  final String text;
  final String projectPath;
  final String? projectId;
  final String? workspaceProjectName;
  final int useCount;
  final bool isFavorite;
  final DateTime createdAt;
  final DateTime lastUsedAt;
  final DateTime updatedAt;
  final String commandKind;
  final List<String> bridgeIds;
  final List<String> bridgeNames;
  final Map<String, PromptHistoryClientStat> clientStats;
  final Map<String, PromptHistorySessionStat> sessionStats;
  final List<PromptHistorySource> sources;

  const PromptHistoryEntry({
    required this.id,
    required this.text,
    required this.projectPath,
    this.projectId,
    this.workspaceProjectName,
    required this.useCount,
    required this.isFavorite,
    required this.createdAt,
    required this.lastUsedAt,
    required this.updatedAt,
    required this.commandKind,
    required this.bridgeIds,
    required this.bridgeNames,
    required this.clientStats,
    required this.sessionStats,
    this.sources = const [],
  });

  /// Display name for the project (last path component or empty string).
  String get projectName {
    if (workspaceProjectName?.isNotEmpty == true) {
      return workspaceProjectName!;
    }
    if (projectPath.isEmpty) return '';
    return projectPath.split('/').last;
  }

  bool get isLegacy => id.startsWith('v1_');

  PromptHistoryEntry copyWith({
    int? useCount,
    bool? isFavorite,
    DateTime? lastUsedAt,
    DateTime? updatedAt,
    String? projectId,
    String? workspaceProjectName,
    Map<String, PromptHistoryClientStat>? clientStats,
    Map<String, PromptHistorySessionStat>? sessionStats,
  }) {
    return PromptHistoryEntry(
      id: id,
      text: text,
      projectPath: projectPath,
      projectId: projectId ?? this.projectId,
      workspaceProjectName: workspaceProjectName ?? this.workspaceProjectName,
      useCount: useCount ?? this.useCount,
      isFavorite: isFavorite ?? this.isFavorite,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      updatedAt: updatedAt ?? this.updatedAt,
      commandKind: commandKind,
      bridgeIds: bridgeIds,
      bridgeNames: bridgeNames,
      clientStats: clientStats ?? this.clientStats,
      sessionStats: sessionStats ?? this.sessionStats,
      sources: sources,
    );
  }

  PromptHistoryEntry merge(PromptHistoryEntry other) {
    final clients = Map<String, PromptHistoryClientStat>.from(clientStats);
    for (final item in other.clientStats.entries) {
      final current = clients[item.key];
      clients[item.key] = current == null
          ? item.value
          : PromptHistoryClientStat(
              useCount: current.useCount + item.value.useCount,
              lastUsedAt: _maxIso(current.lastUsedAt, item.value.lastUsedAt),
              clientName: item.value.clientName ?? current.clientName,
            );
    }

    final sessions = Map<String, PromptHistorySessionStat>.from(sessionStats);
    for (final item in other.sessionStats.entries) {
      final current = sessions[item.key];
      sessions[item.key] = current == null
          ? item.value
          : PromptHistorySessionStat(
              useCount: current.useCount + item.value.useCount,
              lastUsedAt: _maxIso(current.lastUsedAt, item.value.lastUsedAt),
            );
    }

    return PromptHistoryEntry(
      id: id,
      text: text,
      projectPath: projectPath,
      projectId: projectId,
      workspaceProjectName: workspaceProjectName,
      useCount: useCount + other.useCount,
      isFavorite: isFavorite || other.isFavorite,
      createdAt: createdAt.isBefore(other.createdAt)
          ? createdAt
          : other.createdAt,
      lastUsedAt: lastUsedAt.isAfter(other.lastUsedAt)
          ? lastUsedAt
          : other.lastUsedAt,
      updatedAt: updatedAt.isAfter(other.updatedAt)
          ? updatedAt
          : other.updatedAt,
      commandKind: commandKind == 'none' ? other.commandKind : commandKind,
      bridgeIds: {...bridgeIds, ...other.bridgeIds}.toList(),
      bridgeNames: {...bridgeNames, ...other.bridgeNames}.toList(),
      clientStats: clients,
      sessionStats: sessions,
      sources: _mergeSources(sources, other.sources),
    );
  }

  static List<PromptHistorySource> _mergeSources(
    List<PromptHistorySource> left,
    List<PromptHistorySource> right,
  ) {
    final merged = <String, PromptHistorySource>{};
    for (final source in [...left, ...right]) {
      merged['${source.bridgeId}\u0000${source.id}'] = source;
    }
    return merged.values.toList();
  }
}

class PromptHistorySyncStatus {
  final String bridgeId;
  final String bridgeUrl;
  final String bridgeName;
  final DateTime? lastSyncAt;
  final int revision;
  final int entryCount;
  final String? error;

  const PromptHistorySyncStatus({
    required this.bridgeId,
    required this.bridgeUrl,
    required this.bridgeName,
    this.lastSyncAt,
    required this.revision,
    required this.entryCount,
    this.error,
  });
}

class PromptHistorySyncTarget {
  final String bridgeId;
  final String bridgeUrl;
  final String bridgeName;

  const PromptHistorySyncTarget({
    required this.bridgeId,
    required this.bridgeUrl,
    required this.bridgeName,
  });
}

class _CachedPromptRow {
  final String cacheKey;
  final String bridgeId;
  final PromptHistoryEntry entry;
  final String displayKey;
  final String searchHaystackLower;
  final bool isDeleted;

  _CachedPromptRow({
    required this.cacheKey,
    required this.bridgeId,
    required this.entry,
    required this.isDeleted,
  }) : displayKey = PromptHistoryService._displayMergeKey(entry.text),
       searchHaystackLower = _buildSearchHaystack(entry.text);

  _CachedPromptRow._({
    required this.cacheKey,
    required this.bridgeId,
    required this.entry,
    required this.displayKey,
    required this.searchHaystackLower,
    required this.isDeleted,
  });

  static String _buildSearchHaystack(String text) {
    final formatted = formatCommandText(text);
    final rawLower = text.toLowerCase();
    if (identical(formatted, text) || formatted == text) {
      return rawLower;
    }
    return '$rawLower\u0000${formatted.toLowerCase()}';
  }

  _CachedPromptRow copyWith({PromptHistoryEntry? entry, bool? isDeleted}) {
    return _CachedPromptRow._(
      cacheKey: cacheKey,
      bridgeId: bridgeId,
      entry: entry ?? this.entry,
      displayKey: displayKey,
      searchHaystackLower: searchHaystackLower,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}

/// Service for managing Prompt History 2.0 cache and Bridge sync.
///
/// The Bridge is the SSoT. The local SQLite database is a persistent cache,
/// backed by an in-memory cache so opening the history UI, searching,
/// filtering, sorting, and recalling prompts via ↑/↓ complete synchronously
/// without showing loading spinners.
class PromptHistoryService {
  static const _clientDeviceIdKey = 'prompt_history_client_device_id_v2';
  static const _bridgeAliasMapKey = 'prompt_history_bridge_alias_map_v2';
  static const _defaultSelfOnlyKey = 'prompt_history_default_self_only_v2';
  static const _defaultProjectOnlyKey =
      'prompt_history_default_project_only_v2';
  static const _defaultBridgeOnlyKey = 'prompt_history_default_bridge_only_v2';
  static const _defaultFavoritesOnlyKey =
      'prompt_history_default_favorites_only_v2';
  static const _defaultCommandsOnlyKey =
      'prompt_history_default_commands_only_v2';
  static const _filtersExpandedKey = 'prompt_history_filters_expanded_v2';
  static const _defaultSortOrderKey = 'prompt_history_default_sort_order_v2';
  static const _syncTimeout = Duration(seconds: 8);

  final DatabaseService _dbService;
  SshBridgeTunnelService? _sshBridgeTunnelService;
  final _changesController = StreamController<void>.broadcast();

  final Map<String, _CachedPromptRow> _cacheRows = {};
  final Map<String, _CachedPromptRow> _legacyRows = {};
  final Map<String, int> _syncedRevisions = {};
  final Map<String, int> _knownBridgeRevisions = {};
  final Map<String, Future<String?>> _inFlightSyncs = {};

  bool _cacheLoaded = false;
  bool _prefsLoaded = false;
  Future<void>? _warmUpFuture;

  String? _cachedClientDeviceId;
  PromptHistoryFilters? _cachedDefaultFilters;
  bool? _cachedFiltersExpanded;
  PromptSortOrder? _cachedSortOrder;
  Map<String, String>? _cachedBridgeAliases;

  PromptHistoryService(this._dbService, {this._sshBridgeTunnelService});

  void setSshBridgeTunnelService(SshBridgeTunnelService? service) {
    _sshBridgeTunnelService = service;
  }

  Future<Database?> get _db => _dbService.database;

  /// Emits whenever the cached prompt history entries change (sync, record,
  /// favorite toggle, delete, restore).
  Stream<void> get changes => _changesController.stream;

  /// Whether both SQLite cache and preferences are already loaded in memory
  /// for zero-latency synchronous rendering.
  bool get isMemoryCacheReady => _cacheLoaded && _prefsLoaded;

  /// Cached preferences available synchronously once [warmUp] completes.
  PromptHistoryFilters get cachedDefaultFilters =>
      _cachedDefaultFilters ?? const PromptHistoryFilters();

  bool get cachedFiltersExpanded => _cachedFiltersExpanded ?? false;

  PromptSortOrder get cachedSortOrder =>
      _cachedSortOrder ?? PromptSortOrder.frequency;

  void _notifyChanges() {
    if (!_changesController.isClosed) {
      _changesController.add(null);
    }
  }

  /// Preloads preferences and SQLite cache into memory so the first open of
  /// the prompt history sheet renders on frame 0 with no loading spinner.
  Future<void> warmUp() {
    if (isMemoryCacheReady) return Future.value();
    return _warmUpFuture ??= _runWarmUp().whenComplete(() {
      _warmUpFuture = null;
    });
  }

  Future<void> _runWarmUp() async {
    await Future.wait([_loadPrefsIntoMemory(), _loadCacheIntoMemory()]);
  }

  Future<void> _loadPrefsIntoMemory() async {
    if (_prefsLoaded) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      var deviceId = prefs.getString(_clientDeviceIdKey);
      if (deviceId == null || deviceId.isEmpty) {
        deviceId = generateUuidV4();
        await prefs.setString(_clientDeviceIdKey, deviceId);
      }
      _cachedClientDeviceId = deviceId;
      _cachedDefaultFilters = PromptHistoryFilters(
        selfOnly: prefs.getBool(_defaultSelfOnlyKey) ?? false,
        currentProjectOnly: prefs.getBool(_defaultProjectOnlyKey) ?? false,
        currentBridgeOnly: prefs.getBool(_defaultBridgeOnlyKey) ?? false,
        favoritesOnly: prefs.getBool(_defaultFavoritesOnlyKey) ?? false,
        commandsOnly: prefs.getBool(_defaultCommandsOnlyKey) ?? false,
      );
      _cachedFiltersExpanded = prefs.getBool(_filtersExpandedKey) ?? false;
      _cachedSortOrder = _decodeSortOrder(
        prefs.getString(_defaultSortOrderKey),
      );
      final rawAliases = prefs.getString(_bridgeAliasMapKey);
      if (rawAliases != null && rawAliases.isNotEmpty) {
        try {
          final decoded = jsonDecode(rawAliases) as Map<String, dynamic>;
          _cachedBridgeAliases = decoded.map(
            (key, value) => MapEntry(key, value as String),
          );
        } catch (e) {
          logger.warning('[PromptHistory] bridge alias map decode failed', e);
          _cachedBridgeAliases = const {};
        }
      } else {
        _cachedBridgeAliases = const {};
      }
      _prefsLoaded = true;
    } catch (e) {
      logger.warning('[PromptHistory] prefs warmUp skipped', e);
    }
  }

  Future<void> _loadCacheIntoMemory() async {
    if (_cacheLoaded) return;
    final db = await _db;
    if (db == null) {
      _cacheLoaded = true;
      return;
    }
    try {
      final results = await Future.wait([
        db.query('prompt_history_cache'),
        db.query('prompt_history_sync_status'),
        db.query('prompt_history'),
      ]);
      final cacheRows = results[0];
      final statusRows = results[1];
      final legacyRows = results[2];

      _cacheRows.clear();
      for (final row in cacheRows) {
        final cached = _cachedRowFromDbRow(row);
        _cacheRows[cached.cacheKey] = cached;
      }

      _syncedRevisions.clear();
      for (final row in statusRows) {
        final bridgeId = row['bridge_id'] as String?;
        final revision = row['revision'] as int?;
        final error = row['error'] as String?;
        if (bridgeId != null && revision != null && error == null) {
          _syncedRevisions[bridgeId] = revision;
        }
      }

      _legacyRows.clear();
      for (final row in legacyRows) {
        final entry = _legacyEntryFromRow(row);
        final cached = _CachedPromptRow(
          cacheKey: 'local\u0000${entry.id}',
          bridgeId: 'local',
          entry: entry,
          isDeleted: false,
        );
        _legacyRows[cached.cacheKey] = cached;
      }

      _cacheLoaded = true;
    } catch (e) {
      logger.warning('[PromptHistory] cache warmUp failed', e);
    }
  }

  @visibleForTesting
  void invalidateMemoryCache() {
    _cacheLoaded = false;
    _prefsLoaded = false;
    _cacheRows.clear();
    _legacyRows.clear();
    _syncedRevisions.clear();
    _knownBridgeRevisions.clear();
    _cachedClientDeviceId = null;
    _cachedDefaultFilters = null;
    _cachedFiltersExpanded = null;
    _cachedSortOrder = null;
    _cachedBridgeAliases = null;
  }

  /// Subscribes to live Bridge prompt history status and mutation updates so
  /// the local cache stays fresh in the background without opening extra
  /// WebSocket connections. Returns a callback that cancels the subscriptions.
  VoidCallback attachToBridge(BridgeService bridgeService) {
    final statusSub = bridgeService.promptHistoryStatus.listen((status) {
      if (status.bridgeInstanceId.isEmpty) return;
      _knownBridgeRevisions[status.bridgeInstanceId] = status.revision;
      final localRev = _syncedRevisions[status.bridgeInstanceId];
      final hasLocalRows = _hasRowsForBridge(status.bridgeInstanceId);
      if (localRev == status.revision &&
          (hasLocalRows || status.entryCount == 0)) {
        return;
      }
      unawaited(syncConnectedBridge(bridgeService));
    });

    final mutationSub = bridgeService.promptHistoryMutationResults.listen((
      result,
    ) {
      if (!result.success || result.entry == null) return;
      final bridgeId =
          result.bridgeInstanceId ??
          bridgeService.promptHistoryBridgeId ??
          bridgeIdForUrl(bridgeService.lastUrl);
      if (bridgeId == null || bridgeId.isEmpty) return;
      unawaited(
        _applySingleServerEntry(
          bridgeId: bridgeId,
          bridgeUrl: _redactBridgeUrl(bridgeService.lastUrl ?? ''),
          bridgeName: bridgeId,
          entry: result.entry!,
          revision: result.revision,
        ),
      );
    });

    return () {
      unawaited(statusSub.cancel());
      unawaited(mutationSub.cancel());
    };
  }

  void dispose() {
    unawaited(_changesController.close());
  }

  Future<String> get clientDeviceId async {
    if (_cachedClientDeviceId != null && _cachedClientDeviceId!.isNotEmpty) {
      return _cachedClientDeviceId!;
    }
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_clientDeviceIdKey);
    if (existing != null && existing.isNotEmpty) {
      _cachedClientDeviceId = existing;
      return existing;
    }
    final value = generateUuidV4();
    await prefs.setString(_clientDeviceIdKey, value);
    _cachedClientDeviceId = value;
    return value;
  }

  Future<String> get clientName async => 'CC Pocket';

  Future<Map<String, String>> getBridgeAliasMap() async {
    if (_cachedBridgeAliases != null) return _cachedBridgeAliases!;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_bridgeAliasMapKey);
    if (raw == null || raw.isEmpty) {
      _cachedBridgeAliases = const {};
      return const {};
    }
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final mapped = decoded.map(
        (key, value) => MapEntry(key, value as String),
      );
      _cachedBridgeAliases = mapped;
      return mapped;
    } catch (e) {
      logger.warning('[PromptHistory] bridge alias map decode failed', e);
      return const {};
    }
  }

  Future<void> _rememberBridgeAlias({
    required String aliasBridgeId,
    required String canonicalBridgeId,
  }) async {
    if (aliasBridgeId.isEmpty || canonicalBridgeId.isEmpty) return;
    final current = await getBridgeAliasMap();
    if (current[aliasBridgeId] == canonicalBridgeId &&
        current[canonicalBridgeId] == canonicalBridgeId) {
      return;
    }
    final aliases = Map<String, String>.from(current);
    aliases[aliasBridgeId] = canonicalBridgeId;
    aliases[canonicalBridgeId] = canonicalBridgeId;
    _cachedBridgeAliases = Map.unmodifiable(aliases);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_bridgeAliasMapKey, jsonEncode(aliases));
  }

  Future<PromptHistoryFilters> getDefaultFilters() async {
    if (_cachedDefaultFilters != null) return _cachedDefaultFilters!;
    final prefs = await SharedPreferences.getInstance();
    final filters = PromptHistoryFilters(
      selfOnly: prefs.getBool(_defaultSelfOnlyKey) ?? false,
      currentProjectOnly: prefs.getBool(_defaultProjectOnlyKey) ?? false,
      currentBridgeOnly: prefs.getBool(_defaultBridgeOnlyKey) ?? false,
      favoritesOnly: prefs.getBool(_defaultFavoritesOnlyKey) ?? false,
      commandsOnly: prefs.getBool(_defaultCommandsOnlyKey) ?? false,
    );
    _cachedDefaultFilters = filters;
    _cachedSortOrder ??= _decodeSortOrder(
      prefs.getString(_defaultSortOrderKey),
    );
    return filters;
  }

  Future<void> setDefaultFilters(PromptHistoryFilters filters) async {
    _cachedDefaultFilters = filters;
    try {
      final prefs = await SharedPreferences.getInstance();
      await Future.wait([
        prefs.setBool(_defaultSelfOnlyKey, filters.selfOnly),
        prefs.setBool(_defaultProjectOnlyKey, filters.currentProjectOnly),
        prefs.setBool(_defaultBridgeOnlyKey, filters.currentBridgeOnly),
        prefs.setBool(_defaultFavoritesOnlyKey, filters.favoritesOnly),
        prefs.setBool(_defaultCommandsOnlyKey, filters.commandsOnly),
      ]);
    } catch (e) {
      logger.warning('[PromptHistory] setDefaultFilters failed', e);
    }
  }

  Future<bool> getFiltersExpanded() async {
    if (_cachedFiltersExpanded != null) return _cachedFiltersExpanded!;
    final prefs = await SharedPreferences.getInstance();
    final value = prefs.getBool(_filtersExpandedKey) ?? false;
    _cachedFiltersExpanded = value;
    return value;
  }

  Future<void> setFiltersExpanded(bool value) async {
    _cachedFiltersExpanded = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_filtersExpandedKey, value);
    } catch (e) {
      logger.warning('[PromptHistory] setFiltersExpanded failed', e);
    }
  }

  Future<PromptSortOrder> getDefaultSortOrder() async {
    if (_cachedSortOrder != null) return _cachedSortOrder!;
    try {
      final prefs = await SharedPreferences.getInstance();
      final value = _decodeSortOrder(prefs.getString(_defaultSortOrderKey));
      _cachedSortOrder = value;
      return value;
    } catch (_) {
      return PromptSortOrder.frequency;
    }
  }

  Future<void> setDefaultSortOrder(PromptSortOrder sortOrder) async {
    _cachedSortOrder = sortOrder;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_defaultSortOrderKey, sortOrder.name);
    } catch (e) {
      logger.warning('[PromptHistory] setDefaultSortOrder failed', e);
    }
  }

  static PromptSortOrder _decodeSortOrder(String? raw) {
    return switch (raw) {
      'recency' => PromptSortOrder.recency,
      'favoritesFirst' => PromptSortOrder.favoritesFirst,
      _ => PromptSortOrder.frequency,
    };
  }

  Future<void> setDefaultSelfOnly(bool value) async {
    final current = _cachedDefaultFilters;
    if (current != null) {
      _cachedDefaultFilters = current.copyWith(selfOnly: value);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_defaultSelfOnlyKey, value);
  }

  Future<void> setDefaultFavoritesOnly(bool value) async {
    final current = _cachedDefaultFilters;
    if (current != null) {
      _cachedDefaultFilters = current.copyWith(favoritesOnly: value);
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_defaultFavoritesOnlyKey, value);
  }

  String? bridgeIdForUrl(String? url) {
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || uri.host.isEmpty) return null;
    final port = uri.hasPort
        ? uri.port
        : uri.scheme.toLowerCase() == 'wss'
        ? 443
        : 80;
    return endpointIdentityKey(uri.host, port);
  }

  // ---------------------------------------------------------------------------
  // Recording
  // ---------------------------------------------------------------------------

  Future<void> recordPrompt(
    String text, {
    String projectPath = '',
    SessionWorkspaceInfo? workspace,
    BridgeService? bridgeService,
    String? sessionId,
  }) async {
    final trimmed = text.trim();
    if (!_shouldRecord(trimmed)) return;

    await _recordPromptV1(trimmed, projectPath: projectPath);

    final bridgeUrl = bridgeService?.lastUrl;
    final bridgeId =
        bridgeService?.promptHistoryBridgeId ?? bridgeIdForUrl(bridgeUrl);
    final clientId = await clientDeviceId;
    final name = await clientName;
    final usedAt = DateTime.now().toUtc().toIso8601String();

    if (bridgeService?.isConnected == true && bridgeId != null) {
      bridgeService!.send(
        ClientMessage.recordPromptHistory(
          text: trimmed,
          projectPath: projectPath,
          projectId: workspace?.projectId,
          projectName: workspace?.projectName,
          clientId: clientId,
          clientName: name,
          sessionId: sessionId,
          usedAt: usedAt,
        ),
      );
      await _recordCacheUse(
        bridgeId: bridgeId,
        bridgeUrl: _redactBridgeUrl(bridgeUrl!),
        bridgeName: bridgeId,
        text: trimmed,
        projectPath: projectPath,
        projectId: workspace?.projectId,
        projectName: workspace?.projectName,
        clientId: clientId,
        clientName: name,
        sessionId: sessionId,
        usedAt: usedAt,
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Sync
  // ---------------------------------------------------------------------------

  Future<List<PromptHistorySyncStatus>> syncAll({
    MachineManagerService? machineManager,
    BridgeService? bridgeService,
  }) async {
    await warmUp();
    if (bridgeService?.isSuspendedForBackground == true) {
      return getSyncStatuses();
    }
    final targets = <PromptHistorySyncTarget>[];
    final seen = <String>{};
    void addTarget(PromptHistorySyncTarget target) {
      final key = target.bridgeId.isNotEmpty
          ? target.bridgeId
          : target.bridgeUrl;
      if (seen.add(key)) {
        targets.add(target);
      }
    }

    final currentUrl = bridgeService?.lastUrl;
    final currentBridgeId = bridgeIdForUrl(currentUrl);
    final connectedCanonicalId =
        bridgeService?.promptHistoryBridgeId ?? currentBridgeId;

    String? connectedStatusId;
    if (bridgeService != null &&
        bridgeService.isConnected &&
        currentUrl != null &&
        connectedCanonicalId != null) {
      seen.add(connectedCanonicalId);
      if (currentBridgeId != null) seen.add(currentBridgeId);
      connectedStatusId = await syncConnectedBridge(bridgeService);
      if (connectedStatusId != null) seen.add(connectedStatusId);
    } else if (currentUrl != null && currentBridgeId != null) {
      addTarget(
        PromptHistorySyncTarget(
          bridgeId: currentBridgeId,
          bridgeUrl: currentUrl,
          bridgeName: currentBridgeId,
        ),
      );
    }

    final tunnelService = _sshBridgeTunnelService;
    final temporaryTunnelMachineIds = <String>{};
    try {
      if (machineManager != null &&
          tunnelService?.isSuspendedForBackground != true) {
        final aliases = await getBridgeAliasMap();
        for (final item in machineManager.machinesWithStatus) {
          if (item.status != MachineStatus.online) continue;
          final machineId = item.machine.id;
          final hadTunnel = tunnelService?.hasTunnel(machineId) ?? false;
          final String bridgeUrl;
          try {
            bridgeUrl = await machineManager.buildWsUrl(machineId);
          } catch (e) {
            logger.warning(
              '[PromptHistory] Failed to resolve URL for $machineId',
              e,
            );
            continue;
          }
          if (!hadTunnel && (tunnelService?.hasTunnel(machineId) ?? false)) {
            temporaryTunnelMachineIds.add(machineId);
          }
          final targetBridgeId = bridgeIdForUrl(bridgeUrl) ?? machineId;
          final canonical = aliases[targetBridgeId] ?? targetBridgeId;
          if (seen.contains(canonical) || seen.contains(targetBridgeId)) {
            continue;
          }
          addTarget(
            PromptHistorySyncTarget(
              bridgeId: targetBridgeId,
              bridgeUrl: bridgeUrl,
              bridgeName: item.machine.displayName,
            ),
          );
        }
      }

      final currentStatusIds = <String>{?connectedStatusId};
      if (targets.isNotEmpty) {
        final results = await Future.wait(targets.map(syncBridge));
        for (final statusId in results) {
          if (statusId != null) currentStatusIds.add(statusId);
        }
      }
      if (currentStatusIds.isNotEmpty) {
        await _pruneSyncStatuses(currentStatusIds);
      }
      return await getSyncStatuses();
    } finally {
      if (tunnelService != null && temporaryTunnelMachineIds.isNotEmpty) {
        final activeBridgePort = _extractLoopbackPort(bridgeService?.lastUrl);
        final activeTunnelMachineId = activeBridgePort != null
            ? tunnelService.machineIdForLocalPort(activeBridgePort)
            : null;
        for (final machineId in temporaryTunnelMachineIds) {
          if (machineId == activeTunnelMachineId) continue;
          await tunnelService.closeForMachine(machineId);
        }
      }
    }
  }

  static int? _extractLoopbackPort(String? url) {
    if (url == null || url.isEmpty) return null;
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasPort) return null;
    if (uri.host != '127.0.0.1' && uri.host != 'localhost') return null;
    return uri.port;
  }

  /// Syncs prompt history over the already-open [bridgeService] WebSocket
  /// connection, avoiding a new TCP/WS handshake.
  ///
  /// When the Bridge has already advertised the same revision via
  /// `prompt_history_status` and [force] is false, this returns immediately
  /// without sending any network traffic.
  Future<String?> syncConnectedBridge(
    BridgeService bridgeService, {
    bool force = false,
  }) async {
    final bridgeUrl = bridgeService.lastUrl;
    if (!bridgeService.isConnected || bridgeUrl == null) return null;
    final db = await _db;
    if (db == null) return null;

    await warmUp();
    final aliasBridgeId = bridgeIdForUrl(bridgeUrl);
    final aliases = await getBridgeAliasMap();
    final rawBridgeId = bridgeService.promptHistoryBridgeId ?? aliasBridgeId;
    if (rawBridgeId == null || rawBridgeId.isEmpty) return null;
    final canonicalId = aliases[rawBridgeId] ?? rawBridgeId;

    final localRev = _syncedRevisions[canonicalId];
    final knownRev = _knownBridgeRevisions[canonicalId];
    if (!force &&
        localRev != null &&
        knownRev != null &&
        localRev == knownRev &&
        _hasRowsForBridge(canonicalId)) {
      return canonicalId;
    }

    final inflight = _inFlightSyncs[canonicalId];
    if (inflight != null) return inflight;

    final future = _runSyncConnectedBridge(
      bridgeService: bridgeService,
      bridgeUrl: bridgeUrl,
      aliasBridgeId: aliasBridgeId ?? canonicalId,
      canonicalId: canonicalId,
      sinceRevision: (!force && _hasRowsForBridge(canonicalId))
          ? localRev
          : null,
    );
    _inFlightSyncs[canonicalId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSyncs[canonicalId], future)) {
        _inFlightSyncs.remove(canonicalId);
      }
    }
  }

  Future<String?> _runSyncConnectedBridge({
    required BridgeService bridgeService,
    required String bridgeUrl,
    required String aliasBridgeId,
    required String canonicalId,
    required int? sinceRevision,
  }) async {
    final clientId = await clientDeviceId;
    final name = await clientName;
    final completer = Completer<ServerMessage>();

    late final StreamSubscription<PromptHistorySyncResultMessage> resultSub;
    late final StreamSubscription<ServerMessage> messageSub;

    void finish(ServerMessage message) {
      if (!completer.isCompleted) completer.complete(message);
    }

    resultSub = bridgeService.promptHistorySyncResults.listen(finish);
    messageSub = bridgeService.messages.listen((msg) {
      if (msg is ErrorMessage &&
          (msg.errorCode == 'unsupported_message' ||
              msg.errorCode == 'incompatible_protocol')) {
        finish(msg);
      }
    });

    try {
      bridgeService.requestPromptHistorySync(
        clientId: clientId,
        clientName: name,
        sinceRevision: sinceRevision,
        includeDeleted: true,
      );
      final result = await completer.future.timeout(_syncTimeout);
      return await _handleSyncResult(
        result: result,
        aliasBridgeId: aliasBridgeId,
        fallbackBridgeId: canonicalId,
        bridgeUrl: bridgeUrl,
        bridgeName: canonicalId,
      );
    } catch (e) {
      await _upsertSyncStatus(
        bridgeId: canonicalId,
        bridgeUrl: _redactBridgeUrl(bridgeUrl),
        bridgeName: canonicalId,
        error: '$e',
      );
      return canonicalId;
    } finally {
      unawaited(resultSub.cancel());
      unawaited(messageSub.cancel());
    }
  }

  Future<String?> syncBridge(
    PromptHistorySyncTarget target, {
    bool force = false,
  }) async {
    final db = await _db;
    if (db == null) return null;
    await warmUp();
    final aliases = await getBridgeAliasMap();
    final canonicalId = aliases[target.bridgeId] ?? target.bridgeId;

    final inflight = _inFlightSyncs[canonicalId];
    if (inflight != null) return inflight;

    final localRev = _syncedRevisions[canonicalId];
    final sinceRevision = (!force && _hasRowsForBridge(canonicalId))
        ? localRev
        : null;

    final future = _runSyncBridgeSocket(
      target: target,
      sinceRevision: sinceRevision,
    );
    _inFlightSyncs[canonicalId] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSyncs[canonicalId], future)) {
        _inFlightSyncs.remove(canonicalId);
      }
    }
  }

  Future<String?> _runSyncBridgeSocket({
    required PromptHistorySyncTarget target,
    required int? sinceRevision,
  }) async {
    final clientId = await clientDeviceId;
    final name = await clientName;
    WebSocketChannel? channel;

    try {
      channel = BridgeKeyProof.connect(Uri.parse(target.bridgeUrl));
      final result = await performPromptHistorySyncHandshake(
        channel: channel,
        syncRequest: ClientMessage.syncPromptHistory(
          clientId: clientId,
          clientName: name,
          sinceRevision: sinceRevision,
          includeDeleted: true,
        ),
      ).timeout(_syncTimeout);

      return await _handleSyncResult(
        result: result,
        aliasBridgeId: target.bridgeId,
        fallbackBridgeId: target.bridgeId,
        bridgeUrl: target.bridgeUrl,
        bridgeName: target.bridgeName,
      );
    } catch (e) {
      await _upsertSyncStatus(
        bridgeId: target.bridgeId,
        bridgeUrl: _redactBridgeUrl(target.bridgeUrl),
        bridgeName: target.bridgeName,
        error: '$e',
      );
      return target.bridgeId;
    } finally {
      unawaited(channel?.sink.close());
    }
  }

  Future<String?> _handleSyncResult({
    required ServerMessage result,
    required String aliasBridgeId,
    required String fallbackBridgeId,
    required String bridgeUrl,
    required String bridgeName,
  }) async {
    final redactedUrl = _redactBridgeUrl(bridgeUrl);
    if (result is PromptHistorySyncResultMessage && result.success) {
      final syncedAt =
          result.syncedAt ?? DateTime.now().toUtc().toIso8601String();
      final canonicalBridgeId = result.bridgeInstanceId ?? fallbackBridgeId;
      final revision = result.revision ?? 0;
      await _rememberBridgeAlias(
        aliasBridgeId: aliasBridgeId,
        canonicalBridgeId: canonicalBridgeId,
      );

      final isNoChange = !result.fullSnapshot && result.entries.isEmpty;
      if (!isNoChange) {
        await _upsertCacheEntries(
          bridgeId: canonicalBridgeId,
          aliasBridgeIds: [aliasBridgeId],
          bridgeUrl: redactedUrl,
          bridgeName: bridgeName,
          revision: revision,
          syncedAt: syncedAt,
          entries: result.entries,
        );
      }

      _syncedRevisions[canonicalBridgeId] = revision;
      _knownBridgeRevisions[canonicalBridgeId] = revision;

      final entryCount = isNoChange
          ? _activeCountForBridge(canonicalBridgeId)
          : result.entries.where((entry) => entry.deletedAt == null).length;

      await _upsertSyncStatus(
        bridgeId: canonicalBridgeId,
        aliasBridgeIds: [aliasBridgeId],
        bridgeUrl: redactedUrl,
        bridgeName: bridgeName,
        lastSyncAt: syncedAt,
        revision: revision,
        entryCount: entryCount,
      );
      return canonicalBridgeId;
    } else {
      final error = result is ErrorMessage
          ? result.message
          : (result as PromptHistorySyncResultMessage).error;
      await _upsertSyncStatus(
        bridgeId: fallbackBridgeId,
        bridgeUrl: redactedUrl,
        bridgeName: bridgeName,
        error: error ?? 'Sync failed',
      );
      return fallbackBridgeId;
    }
  }

  @visibleForTesting
  Future<ServerMessage> performPromptHistorySyncHandshake({
    required WebSocketChannel channel,
    required ClientMessage syncRequest,
  }) async {
    var protocolAccepted = false;
    channel.sink.add(ClientMessage.clientCapabilities().toJson());

    await for (final raw in channel.stream) {
      final json = jsonDecode(raw as String) as Map<String, dynamic>;
      if (json['type'] == 'session_list') {
        final compatibility = ProtocolCompatibility.fromBridgeJson(json);
        if (!compatibility.isCompatible) {
          return ErrorMessage(
            message: compatibility.malformedBridgeRange
                ? 'Bridge advertised a malformed protocol range.'
                : 'App and Bridge protocol ranges do not overlap.',
            errorCode: 'incompatible_protocol',
            protocolVersion: compatibility.bridgeMaxVersion > 0
                ? compatibility.bridgeMaxVersion
                : null,
            minimumProtocolVersion: compatibility.bridgeMinVersion > 0
                ? compatibility.bridgeMinVersion
                : null,
          );
        }
        if (!protocolAccepted) {
          protocolAccepted = true;
          channel.sink.add(syncRequest.toJson());
        }
        continue;
      }

      if (json['type'] == 'error' &&
          json['errorCode'] == 'incompatible_protocol') {
        final compatibility = ProtocolCompatibility.fromBridgeRejectionJson(
          json,
        );
        return ErrorMessage(
          message: json['message'] is String
              ? json['message'] as String
              : 'Bridge rejected the App protocol declaration.',
          errorCode: 'incompatible_protocol',
          protocolVersion: compatibility.bridgeMaxVersion > 0
              ? compatibility.bridgeMaxVersion
              : null,
          minimumProtocolVersion: compatibility.bridgeMinVersion > 0
              ? compatibility.bridgeMinVersion
              : null,
        );
      }

      final message = ServerMessage.fromJson(json);
      if (message is ErrorMessage ||
          (protocolAccepted && message is PromptHistorySyncResultMessage)) {
        return message;
      }
    }
    return const ErrorMessage(message: 'Bridge connection closed during sync.');
  }

  Future<List<PromptHistorySyncStatus>> getSyncStatuses() async {
    final db = await _db;
    if (db == null) return const [];
    final rows = await db.query(
      'prompt_history_sync_status',
      orderBy: 'last_sync_at DESC',
    );
    return rows.map(_statusFromRow).toList();
  }

  // ---------------------------------------------------------------------------
  // Querying
  // ---------------------------------------------------------------------------

  /// Synchronous in-memory query returning entries, total count, and pagination
  /// state. Returns `null` if the memory cache has not finished warming up yet.
  PromptHistoryPage? getPromptsPageSync({
    PromptSortOrder sort = PromptSortOrder.recency,
    String? projectPath,
    PromptHistoryFilters filters = const PromptHistoryFilters(),
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    String query = '',
    int limit = 50,
    int offset = 0,
  }) {
    if (!_cacheLoaded) return null;
    final clientId = _cachedClientDeviceId ?? '';
    return _queryPageFromMemory(
      sort: sort,
      projectPath: projectPath,
      filters: filters,
      clientId: clientId,
      currentProjectPath: currentProjectPath,
      currentProjectId: currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: currentBridgeId,
      query: query,
      limit: limit,
      offset: offset,
    );
  }

  Future<List<PromptHistoryEntry>> getPrompts({
    PromptSortOrder sort = PromptSortOrder.recency,
    String? projectPath,
    PromptHistoryFilters filters = const PromptHistoryFilters(),
    String? currentSessionId,
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    String query = '',
    int limit = 30,
    int offset = 0,
  }) async {
    final db = await _db;
    if (db == null) return const [];

    if (!_cacheLoaded) {
      await _loadCacheIntoMemory();
    }
    final clientId = await clientDeviceId;
    final page = _queryPageFromMemory(
      sort: sort,
      projectPath: projectPath,
      filters: filters,
      clientId: clientId,
      currentProjectPath: currentProjectPath,
      currentProjectId: currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: currentBridgeId,
      query: query,
      limit: limit,
      offset: offset,
    );
    return page.entries;
  }

  PromptHistoryPage _queryPageFromMemory({
    required PromptSortOrder sort,
    String? projectPath,
    required PromptHistoryFilters filters,
    required String clientId,
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    required String query,
    required int limit,
    required int offset,
  }) {
    final queryTerms = _parseQueryTerms(query);
    final useLegacy = _cacheRows.isEmpty && _legacyRows.isNotEmpty;
    final sourceRows = useLegacy ? _legacyRows.values : _cacheRows.values;

    final merged = <String, PromptHistoryEntry>{};
    for (final row in sourceRows) {
      if (row.isDeleted) continue;
      if (queryTerms.isNotEmpty &&
          !_matchesQueryTerms(row.searchHaystackLower, queryTerms)) {
        continue;
      }
      final entry = row.entry;
      if (!useLegacy) {
        if (!matchesFilters(
          entry,
          projectPath: projectPath,
          filters: filters,
          clientId: clientId,
          currentProjectPath: currentProjectPath,
          currentProjectId: currentProjectId,
          currentBotSessionId: currentBotSessionId,
          currentBridgeId: currentBridgeId,
        )) {
          continue;
        }
      } else {
        if (projectPath != null && entry.projectPath != projectPath) continue;
        if (filters.favoritesOnly && !entry.isFavorite) continue;
        if (filters.commandsOnly && entry.commandKind == 'none') continue;
        if (filters.currentProjectOnly) {
          if (currentBotSessionId != null) continue;
          if (currentProjectPath == null ||
              currentProjectPath.trim().isEmpty ||
              entry.projectPath.trim().isEmpty ||
              entry.projectPath != currentProjectPath) {
            continue;
          }
        }
      }

      final current = merged[row.displayKey];
      if (current == null) {
        merged[row.displayKey] = entry;
      } else {
        merged[row.displayKey] = current.lastUsedAt.isAfter(entry.lastUsedAt)
            ? current.merge(entry)
            : entry.merge(current);
      }
    }

    final sorted = merged.values.toList()..sort(_sorter(sort));
    final totalCount = sorted.length;
    if (offset >= totalCount) {
      return PromptHistoryPage(
        entries: const [],
        totalCount: totalCount,
        hasMore: false,
      );
    }
    final end = (offset + limit) < totalCount ? offset + limit : totalCount;
    return PromptHistoryPage(
      entries: sorted.sublist(offset, end),
      totalCount: totalCount,
      hasMore: end < totalCount,
    );
  }

  static List<String> _parseQueryTerms(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    return trimmed
        .toLowerCase()
        .split(_whitespacePattern)
        .where((term) => term.isNotEmpty)
        .toList();
  }

  static bool _matchesQueryTerms(String haystackLower, List<String> terms) {
    for (final term in terms) {
      if (!haystackLower.contains(term)) return false;
    }
    return true;
  }

  static List<PromptHistoryEntry> mergeEntriesForDisplay(
    Iterable<PromptHistoryEntry> entries, {
    PromptSortOrder sort = PromptSortOrder.recency,
  }) {
    final merged = <String, PromptHistoryEntry>{};
    for (final entry in entries) {
      final key = _displayMergeKey(entry.text);
      final current = merged[key];
      if (current == null) {
        merged[key] = entry;
        continue;
      }
      merged[key] = current.lastUsedAt.isAfter(entry.lastUsedAt)
          ? current.merge(entry)
          : entry.merge(current);
    }
    return merged.values.toList()..sort(_sorter(sort));
  }

  /// Whether [text] contains every whitespace-separated word of [query],
  /// ignoring case. An empty query matches everything.
  static bool matchesQuery(String text, String query) {
    final terms = _parseQueryTerms(query);
    if (terms.isEmpty) return true;
    final haystack = text.toLowerCase();
    return _matchesQueryTerms(haystack, terms);
  }

  static bool matchesFilters(
    PromptHistoryEntry entry, {
    String? projectPath,
    PromptHistoryFilters filters = const PromptHistoryFilters(),
    required String clientId,
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
  }) {
    if (projectPath != null && entry.projectPath != projectPath) return false;
    if (filters.currentProjectOnly) {
      if (currentBotSessionId != null) {
        if (!entry.sessionStats.containsKey(currentBotSessionId) ||
            (currentBridgeId != null &&
                !entry.bridgeIds.contains(currentBridgeId))) {
          return false;
        }
      } else if (currentProjectId?.trim().isNotEmpty == true) {
        if (entry.projectId != currentProjectId) return false;
      } else if (currentProjectPath == null ||
          currentProjectPath.trim().isEmpty ||
          entry.projectPath.trim().isEmpty ||
          entry.projectPath != currentProjectPath) {
        return false;
      }
    }
    if (filters.currentBridgeOnly &&
        (currentBridgeId == null ||
            !entry.bridgeIds.contains(currentBridgeId))) {
      return false;
    }
    if (filters.selfOnly && !entry.clientStats.containsKey(clientId)) {
      return false;
    }
    if (filters.favoritesOnly && !entry.isFavorite) return false;
    if (filters.commandsOnly && entry.commandKind == 'none') return false;
    return true;
  }

  Future<List<String>> getProjectPaths() async {
    final db = await _db;
    if (db == null) return const [];
    final cacheRows = await db.rawQuery(
      "SELECT DISTINCT project_path FROM prompt_history_cache WHERE project_path != '' ORDER BY project_path",
    );
    if (cacheRows.isNotEmpty) {
      return cacheRows.map((r) => r['project_path'] as String).toList();
    }

    final rows = await db.rawQuery(
      "SELECT DISTINCT project_path FROM prompt_history WHERE project_path != '' ORDER BY project_path",
    );
    return rows.map((r) => r['project_path'] as String).toList();
  }

  // ---------------------------------------------------------------------------
  // Mutations
  // ---------------------------------------------------------------------------

  Future<bool> toggleFavorite(
    String id, {
    List<PromptHistorySource> sources = const [],
    BridgeService? bridgeService,
  }) async {
    if (id.startsWith('v1_')) {
      return _toggleLegacyFavorite(int.parse(id.substring(3)));
    }
    final db = await _db;
    if (db == null) return false;

    final nowDt = DateTime.now().toUtc();
    final now = nowDt.toIso8601String();
    final matchingKeys = _matchingMemoryKeys(id, sources);

    bool newValue;
    if (_cacheLoaded && matchingKeys.isNotEmpty) {
      newValue = !matchingKeys.any(
        (key) => _cacheRows[key]?.entry.isFavorite == true,
      );
      for (final key in matchingKeys) {
        final existing = _cacheRows[key];
        if (existing != null) {
          _cacheRows[key] = existing.copyWith(
            entry: existing.entry.copyWith(
              isFavorite: newValue,
              updatedAt: nowDt,
            ),
          );
        }
      }
      _notifyChanges();
    } else {
      final sourceWhere = _sourceWhereClause(id, sources);
      final rows = await db.query(
        'prompt_history_cache',
        where: '${sourceWhere.where} AND deleted_at IS NULL',
        whereArgs: sourceWhere.args,
      );
      if (rows.isEmpty) return false;
      newValue = !rows.any((row) => (row['is_favorite'] as int? ?? 0) == 1);
    }

    final sourceWhere = _sourceWhereClause(id, sources);
    await db.update(
      'prompt_history_cache',
      {
        'is_favorite': newValue ? 1 : 0,
        'favorite_updated_at': now,
        'updated_at': now,
      },
      where: sourceWhere.where,
      whereArgs: sourceWhere.args,
    );
    for (final mutationId in _mutationIdsForConnectedBridge(
      id,
      sources,
      bridgeService,
    )) {
      bridgeService?.send(
        ClientMessage.mutatePromptHistory(
          id: mutationId,
          action: 'favorite',
          isFavorite: newValue,
          updatedAt: now,
        ),
      );
    }
    return newValue;
  }

  Future<void> delete(
    String id, {
    List<PromptHistorySource> sources = const [],
    BridgeService? bridgeService,
  }) async {
    if (id.startsWith('v1_')) {
      await _deleteLegacy(int.parse(id.substring(3)));
      return;
    }
    final db = await _db;
    if (db == null) return;
    final nowDt = DateTime.now().toUtc();
    final now = nowDt.toIso8601String();

    if (_cacheLoaded) {
      var changed = false;
      for (final key in _matchingMemoryKeys(id, sources)) {
        final existing = _cacheRows[key];
        if (existing != null && !existing.isDeleted) {
          _cacheRows[key] = existing.copyWith(
            isDeleted: true,
            entry: existing.entry.copyWith(updatedAt: nowDt),
          );
          changed = true;
        }
      }
      if (changed) _notifyChanges();
    }

    final sourceWhere = _sourceWhereClause(id, sources);
    await db.update(
      'prompt_history_cache',
      {'deleted_at': now, 'updated_at': now},
      where: sourceWhere.where,
      whereArgs: sourceWhere.args,
    );
    for (final mutationId in _mutationIdsForConnectedBridge(
      id,
      sources,
      bridgeService,
    )) {
      bridgeService?.send(
        ClientMessage.mutatePromptHistory(
          id: mutationId,
          action: 'delete',
          updatedAt: now,
        ),
      );
    }
  }

  /// Restores a previously deleted prompt history entry (used for Undo).
  Future<void> restore(
    PromptHistoryEntry entry, {
    BridgeService? bridgeService,
  }) async {
    if (entry.isLegacy) {
      await _restoreLegacy(entry);
      return;
    }
    final db = await _db;
    if (db == null) return;
    final nowDt = DateTime.now().toUtc();
    final now = nowDt.toIso8601String();

    if (_cacheLoaded) {
      var changed = false;
      for (final key in _matchingMemoryKeys(entry.id, entry.sources)) {
        final existing = _cacheRows[key];
        if (existing != null && existing.isDeleted) {
          _cacheRows[key] = existing.copyWith(
            isDeleted: false,
            entry: existing.entry.copyWith(updatedAt: nowDt),
          );
          changed = true;
        }
      }
      if (changed) _notifyChanges();
    }

    final sourceWhere = _sourceWhereClause(entry.id, entry.sources);
    await db.update(
      'prompt_history_cache',
      {'deleted_at': null, 'updated_at': now},
      where: sourceWhere.where,
      whereArgs: sourceWhere.args,
    );
    for (final mutationId in _mutationIdsForConnectedBridge(
      entry.id,
      entry.sources,
      bridgeService,
    )) {
      bridgeService?.send(
        ClientMessage.mutatePromptHistory(
          id: mutationId,
          action: 'restore',
          updatedAt: now,
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------------

  bool _shouldRecord(String text) =>
      text.isNotEmpty && text.length >= 5 && text.length <= 2000;

  bool _hasRowsForBridge(String bridgeId) =>
      _cacheRows.values.any((row) => row.bridgeId == bridgeId);

  int _activeCountForBridge(String bridgeId) => _cacheRows.values
      .where((row) => row.bridgeId == bridgeId && !row.isDeleted)
      .length;

  List<String> _matchingMemoryKeys(
    String fallbackId,
    List<PromptHistorySource> sources,
  ) {
    final cacheSources = sources
        .where((source) => !source.id.startsWith('v1_'))
        .toList();
    if (cacheSources.isEmpty) {
      return [
        for (final row in _cacheRows.values)
          if (row.entry.id == fallbackId) row.cacheKey,
      ];
    }
    final keys = <String>[];
    for (final source in cacheSources) {
      if (source.bridgeId.isEmpty) {
        for (final row in _cacheRows.values) {
          if (row.entry.id == source.id) keys.add(row.cacheKey);
        }
      } else {
        final key = '${source.bridgeId}\u0000${source.id}';
        if (_cacheRows.containsKey(key)) keys.add(key);
      }
    }
    return keys;
  }

  Future<void> _recordPromptV1(String text, {String projectPath = ''}) async {
    final db = await _db;
    if (db == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final updated = await db.rawUpdate(
      '''
      UPDATE prompt_history
      SET use_count = use_count + 1, last_used_at = ?
      WHERE text = ? AND project_path = ?
      ''',
      [now, text, projectPath],
    );
    if (updated == 0) {
      try {
        final id = await db.insert('prompt_history', {
          'text': text,
          'project_path': projectPath,
          'use_count': 1,
          'is_favorite': 0,
          'created_at': now,
          'last_used_at': now,
        });
        if (_cacheLoaded) {
          final entry = _legacyEntryFromRow({
            'id': id,
            'text': text,
            'project_path': projectPath,
            'use_count': 1,
            'is_favorite': 0,
            'created_at': now,
            'last_used_at': now,
          });
          final cached = _CachedPromptRow(
            cacheKey: 'local\u0000${entry.id}',
            bridgeId: 'local',
            entry: entry,
            isDeleted: false,
          );
          _legacyRows[cached.cacheKey] = cached;
          if (_cacheRows.isEmpty) _notifyChanges();
        }
      } catch (e) {
        logger.warning('[PromptHistory] v1 insert conflict, updating', e);
        await db.rawUpdate(
          '''
          UPDATE prompt_history
          SET use_count = use_count + 1, last_used_at = ?
          WHERE text = ? AND project_path = ?
          ''',
          [now, text, projectPath],
        );
      }
    } else if (_cacheLoaded) {
      final nowDt = DateTime.fromMillisecondsSinceEpoch(now);
      for (final entry in _legacyRows.entries.toList()) {
        if (entry.value.entry.text == text &&
            entry.value.entry.projectPath == projectPath) {
          _legacyRows[entry.key] = entry.value.copyWith(
            entry: entry.value.entry.copyWith(
              useCount: entry.value.entry.useCount + 1,
              lastUsedAt: nowDt,
              updatedAt: nowDt,
            ),
          );
        }
      }
      if (_cacheRows.isEmpty) _notifyChanges();
    }
  }

  Future<bool> _toggleLegacyFavorite(int id) async {
    final db = await _db;
    if (db == null) return false;
    final cacheKey = 'local\u0000v1_$id';
    final cached = _legacyRows[cacheKey];
    bool newValue;
    if (_cacheLoaded && cached != null) {
      newValue = !cached.entry.isFavorite;
      _legacyRows[cacheKey] = cached.copyWith(
        entry: cached.entry.copyWith(isFavorite: newValue),
      );
      if (_cacheRows.isEmpty) _notifyChanges();
    } else {
      final rows = await db.query(
        'prompt_history',
        columns: ['is_favorite'],
        where: 'id = ?',
        whereArgs: [id],
      );
      if (rows.isEmpty) return false;
      newValue = (rows.first['is_favorite'] as int) != 1;
    }
    await db.update(
      'prompt_history',
      {'is_favorite': newValue ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    return newValue;
  }

  Future<void> _deleteLegacy(int id) async {
    final db = await _db;
    if (db == null) return;
    if (_cacheLoaded) {
      final removed = _legacyRows.remove('local\u0000v1_$id');
      if (removed != null && _cacheRows.isEmpty) _notifyChanges();
    }
    await db.delete('prompt_history', where: 'id = ?', whereArgs: [id]);
  }

  Future<void> _restoreLegacy(PromptHistoryEntry entry) async {
    final db = await _db;
    if (db == null) return;
    final id = await db.insert('prompt_history', {
      'text': entry.text,
      'project_path': entry.projectPath,
      'use_count': entry.useCount,
      'is_favorite': entry.isFavorite ? 1 : 0,
      'created_at': entry.createdAt.millisecondsSinceEpoch,
      'last_used_at': entry.lastUsedAt.millisecondsSinceEpoch,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    if (_cacheLoaded) {
      final restored = _legacyEntryFromRow({
        'id': id,
        'text': entry.text,
        'project_path': entry.projectPath,
        'use_count': entry.useCount,
        'is_favorite': entry.isFavorite ? 1 : 0,
        'created_at': entry.createdAt.millisecondsSinceEpoch,
        'last_used_at': entry.lastUsedAt.millisecondsSinceEpoch,
      });
      final cached = _CachedPromptRow(
        cacheKey: 'local\u0000${restored.id}',
        bridgeId: 'local',
        entry: restored,
        isDeleted: false,
      );
      _legacyRows[cached.cacheKey] = cached;
      if (_cacheRows.isEmpty) _notifyChanges();
    }
  }

  Future<void> _recordCacheUse({
    required String bridgeId,
    required String bridgeUrl,
    required String bridgeName,
    required String text,
    required String projectPath,
    String? projectId,
    String? projectName,
    required String clientId,
    required String clientName,
    required String usedAt,
    String? sessionId,
  }) async {
    final db = await _db;
    if (db == null) return;
    final id = _stableId(text, projectPath, projectId: projectId);
    final cacheKey = '$bridgeId\u0000$id';
    final usedAtDt = _parseIso(usedAt);

    final rows = await db.query(
      'prompt_history_cache',
      where: 'id = ? AND bridge_id = ?',
      whereArgs: [id, bridgeId],
      limit: 1,
    );

    if (rows.isEmpty) {
      final serverEntry = PromptHistoryServerEntry(
        id: id,
        text: text,
        projectPath: projectPath,
        projectId: projectId,
        projectName: projectName,
        totalUseCount: 1,
        isFavorite: false,
        createdAt: usedAt,
        lastUsedAt: usedAt,
        updatedAt: usedAt,
        commandKind: _detectCommandKind(text),
        clientStats: {
          clientId: PromptHistoryClientStat(
            useCount: 1,
            lastUsedAt: usedAt,
            clientName: clientName,
          ),
        },
        sessionStats: sessionId == null
            ? const {}
            : {
                sessionId: PromptHistorySessionStat(
                  useCount: 1,
                  lastUsedAt: usedAt,
                ),
              },
      );
      await _upsertSingleCacheRow(
        bridgeId: bridgeId,
        bridgeUrl: bridgeUrl,
        bridgeName: bridgeName,
        revision: _syncedRevisions[bridgeId] ?? 0,
        syncedAt: usedAt,
        entry: serverEntry,
      );
      return;
    }

    final row = rows.first;
    final clients = _decodeClientStats(row['client_stats_json'] as String?);
    final currentClient = clients[clientId];
    clients[clientId] = PromptHistoryClientStat(
      useCount: (currentClient?.useCount ?? 0) + 1,
      lastUsedAt: _maxIso(currentClient?.lastUsedAt ?? usedAt, usedAt),
      clientName: clientName,
    );

    final sessions = _decodeSessionStats(row['session_stats_json'] as String?);
    if (sessionId != null) {
      final currentSession = sessions[sessionId];
      sessions[sessionId] = PromptHistorySessionStat(
        useCount: (currentSession?.useCount ?? 0) + 1,
        lastUsedAt: _maxIso(currentSession?.lastUsedAt ?? usedAt, usedAt),
      );
    }

    final newCount = (row['total_use_count'] as int? ?? 0) + 1;
    final newLastUsed = _maxIso(
      row['last_used_at'] as String? ?? usedAt,
      usedAt,
    );
    final newUpdated = _maxIso(row['updated_at'] as String? ?? usedAt, usedAt);

    if (_cacheLoaded) {
      final existing = _cacheRows[cacheKey];
      if (existing != null) {
        _cacheRows[cacheKey] = existing.copyWith(
          isDeleted: false,
          entry: existing.entry.copyWith(
            projectId: projectId ?? existing.entry.projectId,
            workspaceProjectName:
                projectName ?? existing.entry.workspaceProjectName,
            useCount: newCount,
            lastUsedAt: _parseIso(newLastUsed),
            updatedAt: _parseIso(newUpdated),
            clientStats: clients,
            sessionStats: sessions,
          ),
        );
        _notifyChanges();
      } else {
        final built = _cachedRowFromDbRow({
          ...row,
          'project_id': projectId ?? row['project_id'],
          'project_name': projectName ?? row['project_name'],
          'total_use_count': newCount,
          'last_used_at': newLastUsed,
          'updated_at': newUpdated,
          'deleted_at': null,
          'client_stats_json': jsonEncode(
            clients.map((key, value) => MapEntry(key, value.toJson())),
          ),
          'session_stats_json': jsonEncode(
            sessions.map((key, value) => MapEntry(key, value.toJson())),
          ),
        });
        _cacheRows[cacheKey] = built.copyWith(
          entry: built.entry.copyWith(lastUsedAt: usedAtDt),
        );
        _notifyChanges();
      }
    }

    await db.update(
      'prompt_history_cache',
      {
        'project_id': projectId,
        'project_name': projectName,
        'total_use_count': newCount,
        'last_used_at': newLastUsed,
        'updated_at': newUpdated,
        'deleted_at': null,
        'client_stats_json': jsonEncode(
          clients.map((key, value) => MapEntry(key, value.toJson())),
        ),
        'session_stats_json': jsonEncode(
          sessions.map((key, value) => MapEntry(key, value.toJson())),
        ),
        'synced_at': usedAt,
      },
      where: 'id = ? AND bridge_id = ?',
      whereArgs: [id, bridgeId],
    );
  }

  Future<void> _applySingleServerEntry({
    required String bridgeId,
    required String bridgeUrl,
    required String bridgeName,
    required PromptHistoryServerEntry entry,
    int? revision,
  }) async {
    final syncedAt = DateTime.now().toUtc().toIso8601String();
    final effectiveRevision = revision ?? _syncedRevisions[bridgeId] ?? 0;
    await _upsertSingleCacheRow(
      bridgeId: bridgeId,
      bridgeUrl: bridgeUrl,
      bridgeName: bridgeName,
      revision: effectiveRevision,
      syncedAt: syncedAt,
      entry: entry,
    );
    if (revision != null) {
      _syncedRevisions[bridgeId] = revision;
      _knownBridgeRevisions[bridgeId] = revision;
      await _upsertSyncStatus(
        bridgeId: bridgeId,
        bridgeUrl: bridgeUrl,
        bridgeName: bridgeName,
        lastSyncAt: syncedAt,
        revision: revision,
        entryCount: _activeCountForBridge(bridgeId),
      );
    }
  }

  Future<void> _upsertSingleCacheRow({
    required String bridgeId,
    required String bridgeUrl,
    required String bridgeName,
    required int revision,
    required String syncedAt,
    required PromptHistoryServerEntry entry,
  }) async {
    final db = await _db;
    if (db == null) return;
    if (_cacheLoaded) {
      final cached = _cachedRowFromServerEntry(
        bridgeId: bridgeId,
        bridgeName: bridgeName,
        entry: entry,
      );
      _cacheRows[cached.cacheKey] = cached;
      _notifyChanges();
    }
    await db.insert('prompt_history_cache', {
      'id': entry.id,
      'bridge_id': bridgeId,
      'bridge_url': bridgeUrl,
      'bridge_name': bridgeName,
      'text': entry.text,
      'project_path': entry.projectPath,
      'project_id': entry.projectId,
      'project_name': entry.projectName,
      'total_use_count': entry.totalUseCount,
      'is_favorite': entry.isFavorite ? 1 : 0,
      'created_at': entry.createdAt,
      'last_used_at': entry.lastUsedAt,
      'updated_at': entry.updatedAt,
      'favorite_updated_at': entry.favoriteUpdatedAt,
      'deleted_at': entry.deletedAt,
      'command_kind': entry.commandKind,
      'client_stats_json': jsonEncode(
        entry.clientStats.map((key, value) => MapEntry(key, value.toJson())),
      ),
      'session_stats_json': jsonEncode(
        entry.sessionStats.map((key, value) => MapEntry(key, value.toJson())),
      ),
      'synced_revision': revision,
      'synced_at': syncedAt,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> _upsertCacheEntries({
    required String bridgeId,
    List<String> aliasBridgeIds = const [],
    required String bridgeUrl,
    required String bridgeName,
    required int revision,
    required String syncedAt,
    required List<PromptHistoryServerEntry> entries,
  }) async {
    final db = await _db;
    if (db == null) return;
    final removeBridgeIds = {bridgeId, ...aliasBridgeIds};
    final batch = db.batch();
    for (final id in removeBridgeIds) {
      batch.delete(
        'prompt_history_cache',
        where: 'bridge_id = ?',
        whereArgs: [id],
      );
    }
    for (final entry in entries) {
      batch.insert('prompt_history_cache', {
        'id': entry.id,
        'bridge_id': bridgeId,
        'bridge_url': bridgeUrl,
        'bridge_name': bridgeName,
        'text': entry.text,
        'project_path': entry.projectPath,
        'project_id': entry.projectId,
        'project_name': entry.projectName,
        'total_use_count': entry.totalUseCount,
        'is_favorite': entry.isFavorite ? 1 : 0,
        'created_at': entry.createdAt,
        'last_used_at': entry.lastUsedAt,
        'updated_at': entry.updatedAt,
        'favorite_updated_at': entry.favoriteUpdatedAt,
        'deleted_at': entry.deletedAt,
        'command_kind': entry.commandKind,
        'client_stats_json': jsonEncode(
          entry.clientStats.map((key, value) => MapEntry(key, value.toJson())),
        ),
        'session_stats_json': jsonEncode(
          entry.sessionStats.map((key, value) => MapEntry(key, value.toJson())),
        ),
        'synced_revision': revision,
        'synced_at': syncedAt,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);

    if (_cacheLoaded) {
      _cacheRows.removeWhere(
        (_, row) => removeBridgeIds.contains(row.bridgeId),
      );
      for (final entry in entries) {
        final cached = _cachedRowFromServerEntry(
          bridgeId: bridgeId,
          bridgeName: bridgeName,
          entry: entry,
        );
        _cacheRows[cached.cacheKey] = cached;
      }
      _notifyChanges();
    }
  }

  Future<void> _upsertSyncStatus({
    required String bridgeId,
    List<String> aliasBridgeIds = const [],
    required String bridgeUrl,
    required String bridgeName,
    String? lastSyncAt,
    int? revision,
    int? entryCount,
    String? error,
  }) async {
    final db = await _db;
    if (db == null) return;
    for (final id in aliasBridgeIds.where((id) => id != bridgeId)) {
      await db.delete(
        'prompt_history_sync_status',
        where: 'bridge_id = ?',
        whereArgs: [id],
      );
      _syncedRevisions.remove(id);
    }
    await db.insert('prompt_history_sync_status', {
      'bridge_id': bridgeId,
      'bridge_url': bridgeUrl,
      'bridge_name': bridgeName,
      'last_sync_at': lastSyncAt,
      'revision': revision ?? 0,
      'entry_count': entryCount ?? 0,
      'error': error,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> _pruneSyncStatuses(Set<String> keepBridgeIds) async {
    final db = await _db;
    if (db == null || keepBridgeIds.isEmpty) return;
    final placeholders = List.filled(keepBridgeIds.length, '?').join(',');
    await db.delete(
      'prompt_history_sync_status',
      where: 'bridge_id NOT IN ($placeholders)',
      whereArgs: keepBridgeIds.toList(),
    );
  }

  _CachedPromptRow _cachedRowFromDbRow(Map<String, Object?> row) {
    final entry = _entryFromCacheRow(row);
    final bridgeId = row['bridge_id'] as String;
    return _CachedPromptRow(
      cacheKey: '$bridgeId\u0000${entry.id}',
      bridgeId: bridgeId,
      entry: entry,
      isDeleted: row['deleted_at'] != null,
    );
  }

  _CachedPromptRow _cachedRowFromServerEntry({
    required String bridgeId,
    required String bridgeName,
    required PromptHistoryServerEntry entry,
  }) {
    final model = PromptHistoryEntry(
      id: entry.id,
      text: entry.text,
      projectPath: entry.projectPath,
      projectId: entry.projectId,
      workspaceProjectName: entry.projectName,
      useCount: entry.totalUseCount,
      isFavorite: entry.isFavorite,
      createdAt: _parseIso(entry.createdAt),
      lastUsedAt: _parseIso(entry.lastUsedAt),
      updatedAt: _parseIso(entry.updatedAt),
      commandKind: entry.commandKind,
      bridgeIds: [bridgeId],
      bridgeNames: [if (bridgeName.isNotEmpty) bridgeName],
      clientStats: entry.clientStats,
      sessionStats: entry.sessionStats,
      sources: [PromptHistorySource(id: entry.id, bridgeId: bridgeId)],
    );
    return _CachedPromptRow(
      cacheKey: '$bridgeId\u0000${entry.id}',
      bridgeId: bridgeId,
      entry: model,
      isDeleted: entry.deletedAt != null,
    );
  }

  PromptHistoryEntry _entryFromCacheRow(Map<String, Object?> row) {
    final bridgeName = row['bridge_name'] as String? ?? '';
    return PromptHistoryEntry(
      id: row['id'] as String,
      text: row['text'] as String,
      projectPath: row['project_path'] as String? ?? '',
      projectId: row['project_id'] as String?,
      workspaceProjectName: row['project_name'] as String?,
      useCount: row['total_use_count'] as int? ?? 0,
      isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
      createdAt: _parseIso(row['created_at'] as String?),
      lastUsedAt: _parseIso(row['last_used_at'] as String?),
      updatedAt: _parseIso(row['updated_at'] as String?),
      commandKind: row['command_kind'] as String? ?? 'none',
      bridgeIds: [row['bridge_id'] as String],
      bridgeNames: [if (bridgeName.isNotEmpty) bridgeName],
      clientStats: _decodeClientStats(row['client_stats_json'] as String?),
      sessionStats: _decodeSessionStats(row['session_stats_json'] as String?),
      sources: [
        PromptHistorySource(
          id: row['id'] as String,
          bridgeId: row['bridge_id'] as String,
        ),
      ],
    );
  }

  PromptHistoryEntry _legacyEntryFromRow(Map<String, Object?> row) {
    final text = row['text'] as String;
    final projectPath = row['project_path'] as String? ?? '';
    final createdAt = DateTime.fromMillisecondsSinceEpoch(
      row['created_at'] as int? ?? 0,
    );
    final lastUsedAt = DateTime.fromMillisecondsSinceEpoch(
      row['last_used_at'] as int? ?? 0,
    );
    return PromptHistoryEntry(
      id: 'v1_${row['id']}',
      text: text,
      projectPath: projectPath,
      useCount: row['use_count'] as int? ?? 1,
      isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
      createdAt: createdAt,
      lastUsedAt: lastUsedAt,
      updatedAt: lastUsedAt,
      commandKind: _detectCommandKind(text),
      bridgeIds: const ['local'],
      bridgeNames: const ['Local'],
      clientStats: const {},
      sessionStats: const {},
      sources: [PromptHistorySource(id: 'v1_${row['id']}', bridgeId: 'local')],
    );
  }

  PromptHistorySyncStatus _statusFromRow(Map<String, Object?> row) {
    return PromptHistorySyncStatus(
      bridgeId: row['bridge_id'] as String,
      bridgeUrl: row['bridge_url'] as String? ?? '',
      bridgeName: row['bridge_name'] as String? ?? '',
      lastSyncAt: row['last_sync_at'] == null
          ? null
          : DateTime.tryParse(row['last_sync_at'] as String),
      revision: row['revision'] as int? ?? 0,
      entryCount: row['entry_count'] as int? ?? 0,
      error: row['error'] as String?,
    );
  }

  static int Function(PromptHistoryEntry, PromptHistoryEntry) _sorter(
    PromptSortOrder sort,
  ) {
    return switch (sort) {
      PromptSortOrder.recency => (a, b) => b.lastUsedAt.compareTo(a.lastUsedAt),
      PromptSortOrder.frequency => (a, b) {
        final count = b.useCount.compareTo(a.useCount);
        return count != 0 ? count : b.lastUsedAt.compareTo(a.lastUsedAt);
      },
      PromptSortOrder.favoritesFirst => (a, b) {
        if (a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
        return b.lastUsedAt.compareTo(a.lastUsedAt);
      },
    };
  }

  Map<String, PromptHistoryClientStat> _decodeClientStats(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          PromptHistoryClientStat.fromJson(value as Map<String, dynamic>),
        ),
      );
    } catch (_) {
      return const {};
    }
  }

  Map<String, PromptHistorySessionStat> _decodeSessionStats(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map(
        (key, value) => MapEntry(
          key,
          PromptHistorySessionStat.fromJson(value as Map<String, dynamic>),
        ),
      );
    } catch (_) {
      return const {};
    }
  }

  static DateTime _parseIso(String? value) =>
      DateTime.tryParse(value ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0);

  static String _redactBridgeUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.replace(query: '').toString();
  }

  static String _stableId(
    String text,
    String projectPath, {
    String? projectId,
  }) {
    final workspaceKey = projectId?.trim().isNotEmpty == true
        ? 'project:${projectId!.trim()}'
        : projectPath.trim();
    final stableKey = '$workspaceKey\u0000${text.trim()}';
    return 'ph_${sha256.convert(utf8.encode(stableKey)).toString().substring(0, 24)}';
  }

  static String _detectCommandKind(String text) {
    final trimmed = text.trimLeft();
    if (trimmed.startsWith(r'$')) return 'skill';
    if (trimmed.startsWith('/')) return 'slash';
    return 'none';
  }

  static String _displayMergeKey(String text) {
    return formatCommandText(text).trim().replaceAll(_whitespacePattern, ' ');
  }

  static _SourceWhereClause _sourceWhereClause(
    String fallbackId,
    List<PromptHistorySource> sources,
  ) {
    final cacheSources = sources
        .where((source) => !source.id.startsWith('v1_'))
        .toList();
    if (cacheSources.isEmpty) {
      return _SourceWhereClause('id = ?', [fallbackId]);
    }

    final clauses = <String>[];
    final args = <Object?>[];
    for (final source in cacheSources) {
      if (source.bridgeId.isEmpty) {
        clauses.add('id = ?');
        args.add(source.id);
      } else {
        clauses.add('(id = ? AND bridge_id = ?)');
        args.addAll([source.id, source.bridgeId]);
      }
    }
    return _SourceWhereClause('(${clauses.join(' OR ')})', args);
  }

  Iterable<String> _mutationIdsForConnectedBridge(
    String fallbackId,
    List<PromptHistorySource> sources,
    BridgeService? bridgeService,
  ) {
    if (bridgeService == null) return const [];
    if (sources.isEmpty) return [fallbackId];

    final bridgeUrl = bridgeService.lastUrl;
    final currentBridgeId =
        bridgeService.promptHistoryBridgeId ?? bridgeIdForUrl(bridgeUrl);
    if (currentBridgeId == null) return const [];

    return sources
        .where((source) => source.bridgeId == currentBridgeId)
        .map((source) => source.id)
        .toSet();
  }
}

class _SourceWhereClause {
  final String where;
  final List<Object?> args;

  const _SourceWhereClause(this.where, this.args);
}
