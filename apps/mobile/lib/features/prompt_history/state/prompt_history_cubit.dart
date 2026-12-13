import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/logger.dart';
import '../../../services/bridge_service.dart';
import '../../../services/prompt_history_service.dart';
import 'prompt_history_state.dart';

/// Page size for prompt history pagination.
const _pageSize = 50;

/// Duration before the inline Undo banner auto-dismisses.
const _undoBannerDuration = Duration(seconds: 5);

/// Manages the prompt history bottom sheet / desktop palette state.
///
/// When [PromptHistoryService] has already warmed its in-memory cache, the
/// initial state contains the rendered list synchronously on frame 0 so no
/// loading spinner ever flashes. Network synchronization always happens in the
/// background (stale-while-revalidate).
class PromptHistoryCubit extends Cubit<PromptHistoryState> {
  final PromptHistoryService _service;
  final BridgeService? _bridgeService;
  final String? _currentProjectPath;
  final String? _currentProjectId;
  final String? currentBotSessionId;
  final String? _currentBridgeId;

  StreamSubscription<void>? _changesSub;
  Timer? _undoTimer;

  /// Bumped by every [load] so a slower, older result is dropped.
  int _loadGeneration = 0;

  PromptHistoryCubit(
    this._service, {
    this._bridgeService,
    String? currentProjectPath,
    String? currentProjectId,
    this.currentBotSessionId,
    String? currentBridgeId,
    PromptHistoryFilters? initialFilters,
    bool? initialFiltersExpanded,
    PromptSortOrder? initialSortOrder,
  }) : _currentProjectPath = currentProjectPath,
       _currentProjectId = currentProjectId,
       _currentBridgeId = currentBridgeId,
       super(
         _buildInitialState(
           service: _service,
           currentProjectPath: currentProjectPath,
           currentProjectId: currentProjectId,
           currentBotSessionId: currentBotSessionId,
           currentBridgeId: currentBridgeId,
           initialFilters: initialFilters,
           initialFiltersExpanded: initialFiltersExpanded,
           initialSortOrder: initialSortOrder,
         ),
       ) {
    _changesSub = _service.changes.listen((_) {
      if (!isClosed) _refreshFromMemoryCache();
    });
  }

  static PromptHistoryState _buildInitialState({
    required PromptHistoryService service,
    String? currentProjectPath,
    String? currentProjectId,
    String? currentBotSessionId,
    String? currentBridgeId,
    PromptHistoryFilters? initialFilters,
    bool? initialFiltersExpanded,
    PromptSortOrder? initialSortOrder,
  }) {
    if (!service.isMemoryCacheReady) {
      return PromptHistoryState(
        filters: initialFilters ?? const PromptHistoryFilters(),
        filtersExpanded: initialFiltersExpanded ?? false,
        sortOrder: initialSortOrder ?? PromptSortOrder.frequency,
      );
    }

    final filters = initialFilters ?? service.cachedDefaultFilters;
    final filtersExpanded =
        initialFiltersExpanded ?? service.cachedFiltersExpanded;
    final sortOrder = initialSortOrder ?? service.cachedSortOrder;
    final page = service.getPromptsPageSync(
      sort: sortOrder,
      filters: filters,
      currentProjectPath: currentProjectPath,
      currentProjectId: currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: currentBridgeId,
      limit: _pageSize,
      offset: 0,
    );
    if (page == null) {
      return PromptHistoryState(
        filters: filters,
        filtersExpanded: filtersExpanded,
        sortOrder: sortOrder,
      );
    }
    return PromptHistoryState(
      prompts: page.entries,
      sortOrder: sortOrder,
      isLoading: false,
      hasLoadedInitial: true,
      hasMore: page.hasMore,
      totalCount: page.totalCount,
      filters: filters,
      filtersExpanded: filtersExpanded,
    );
  }

  /// Triggers a non-blocking background sync with the connected Bridge.
  ///
  /// The UI never waits for this; any changes arrive silently via
  /// [PromptHistoryService.changes].
  void syncInBackground() {
    final bridge = _bridgeService;
    if (bridge == null || bridge.lastUrl == null) return;
    if (bridge.isConnected) {
      unawaited(_service.syncConnectedBridge(bridge));
      return;
    }
    final bridgeUrl = bridge.lastUrl!;
    final bridgeId =
        bridge.promptHistoryBridgeId ?? _service.bridgeIdForUrl(bridgeUrl);
    if (bridgeId != null) {
      unawaited(
        _service.syncBridge(
          PromptHistorySyncTarget(
            bridgeId: bridgeId,
            bridgeUrl: bridgeUrl,
            bridgeName: bridgeId,
          ),
        ),
      );
    }
  }

  void _refreshFromMemoryCache() {
    final targetLimit = state.prompts.length > _pageSize
        ? state.prompts.length
        : _pageSize;
    final page = _service.getPromptsPageSync(
      sort: state.sortOrder,
      filters: state.filters,
      currentProjectPath: _currentProjectPath,
      currentProjectId: _currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: _currentBridgeId,
      query: state.query,
      limit: targetLimit,
      offset: 0,
    );
    if (page == null || isClosed) return;
    emit(
      state.copyWith(
        prompts: page.entries,
        isLoading: false,
        hasLoadedInitial: true,
        hasMore: page.hasMore,
        totalCount: page.totalCount,
      ),
    );
  }

  bool _applySyncQuery({int limit = _pageSize}) {
    final page = _service.getPromptsPageSync(
      sort: state.sortOrder,
      filters: state.filters,
      currentProjectPath: _currentProjectPath,
      currentProjectId: _currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: _currentBridgeId,
      query: state.query,
      limit: limit,
      offset: 0,
    );
    if (page == null) return false;
    ++_loadGeneration;
    emit(
      state.copyWith(
        prompts: page.entries,
        isLoading: false,
        hasLoadedInitial: true,
        hasMore: page.hasMore,
        totalCount: page.totalCount,
      ),
    );
    return true;
  }

  Future<void> load({bool syncFirst = false}) async {
    if (syncFirst) {
      // Never block initial rendering on network sync.
      syncInBackground();
    }

    if (_applySyncQuery()) return;

    final generation = ++_loadGeneration;
    // Keep current items visible without flashing a spinner during queries.
    if (!state.hasLoadedInitial && state.prompts.isEmpty) {
      emit(state.copyWith(isLoading: true));
    }

    try {
      final prompts = await _service.getPrompts(
        sort: state.sortOrder,
        filters: state.filters,
        currentProjectPath: _currentProjectPath,
        currentProjectId: _currentProjectId,
        currentBotSessionId: currentBotSessionId,
        currentBridgeId: _currentBridgeId,
        query: state.query,
        limit: _pageSize,
        offset: 0,
      );
      if (isClosed || generation != _loadGeneration) return;

      emit(
        state.copyWith(
          prompts: prompts,
          isLoading: false,
          hasLoadedInitial: true,
          hasMore: prompts.length >= _pageSize,
          clearTotalCount: true,
        ),
      );
    } catch (e) {
      logger.error('[PromptHistoryCubit] load failed', e);
      if (isClosed || generation != _loadGeneration) return;
      emit(state.copyWith(isLoading: false, hasLoadedInitial: true));
    }
  }

  Future<void> loadMore() async {
    if (!state.hasMore || state.isLoading) return;

    final syncPage = _service.getPromptsPageSync(
      sort: state.sortOrder,
      filters: state.filters,
      currentProjectPath: _currentProjectPath,
      currentProjectId: _currentProjectId,
      currentBotSessionId: currentBotSessionId,
      currentBridgeId: _currentBridgeId,
      query: state.query,
      limit: _pageSize,
      offset: state.prompts.length,
    );
    if (syncPage != null) {
      emit(
        state.copyWith(
          prompts: [...state.prompts, ...syncPage.entries],
          isLoading: false,
          hasMore: syncPage.hasMore,
          totalCount: syncPage.totalCount,
        ),
      );
      return;
    }

    final generation = _loadGeneration;
    emit(state.copyWith(isLoading: true));

    try {
      final prompts = await _service.getPrompts(
        sort: state.sortOrder,
        filters: state.filters,
        currentProjectPath: _currentProjectPath,
        currentProjectId: _currentProjectId,
        currentBotSessionId: currentBotSessionId,
        currentBridgeId: _currentBridgeId,
        query: state.query,
        limit: _pageSize,
        offset: state.prompts.length,
      );
      if (isClosed || generation != _loadGeneration) return;

      emit(
        state.copyWith(
          prompts: [...state.prompts, ...prompts],
          isLoading: false,
          hasMore: prompts.length >= _pageSize,
        ),
      );
    } catch (e) {
      logger.error('[PromptHistoryCubit] loadMore failed', e);
      if (isClosed || generation != _loadGeneration) return;
      emit(state.copyWith(isLoading: false));
    }
  }

  Future<void> cycleSortOrder() async {
    final next = switch (state.sortOrder) {
      PromptSortOrder.frequency => PromptSortOrder.recency,
      PromptSortOrder.recency => PromptSortOrder.favoritesFirst,
      PromptSortOrder.favoritesFirst => PromptSortOrder.frequency,
    };
    emit(state.copyWith(sortOrder: next));
    unawaited(_service.setDefaultSortOrder(next));
    await load();
  }

  /// Narrows the list to prompts containing [query].
  Future<void> setQuery(String query) async {
    if (query == state.query) return;
    emit(state.copyWith(query: query));
    await load();
  }

  Future<void> restorePreferences({
    required PromptHistoryFilters filters,
    required bool filtersExpanded,
    PromptSortOrder? sortOrder,
    bool syncFirst = false,
  }) async {
    emit(
      state.copyWith(
        filters: filters,
        filtersExpanded: filtersExpanded,
        sortOrder: sortOrder ?? state.sortOrder,
      ),
    );
    await load(syncFirst: syncFirst);
  }

  Future<void> toggleFiltersExpanded() async {
    final next = !state.filtersExpanded;
    emit(state.copyWith(filtersExpanded: next));
    await _service.setFiltersExpanded(next);
  }

  Future<void> setFilters(
    PromptHistoryFilters filters, {
    bool persist = true,
    bool syncFirst = false,
  }) async {
    emit(state.copyWith(filters: filters));
    if (persist && currentBotSessionId == null) {
      unawaited(_service.setDefaultFilters(filters));
    }
    await load(syncFirst: syncFirst);
  }

  Future<void> clearFilters() => setFilters(const PromptHistoryFilters());

  Future<void> toggleFavorite(PromptHistoryEntry entry) async {
    await _service.toggleFavorite(
      entry.id,
      sources: entry.sources,
      bridgeService: _bridgeService,
    );
    if (!_service.isMemoryCacheReady) {
      await load();
    }
  }

  Future<void> delete(PromptHistoryEntry entry) async {
    _undoTimer?.cancel();
    // Optimistically remove from current list even when memory cache is absent.
    final remaining = state.prompts.where((e) => e.id != entry.id).toList();
    emit(
      state.copyWith(
        prompts: remaining,
        lastDeleted: entry,
        totalCount: state.totalCount != null && state.totalCount! > 0
            ? state.totalCount! - 1
            : state.totalCount,
      ),
    );
    _undoTimer = Timer(_undoBannerDuration, () {
      if (!isClosed) dismissUndo();
    });

    await _service.delete(
      entry.id,
      sources: entry.sources,
      bridgeService: _bridgeService,
    );
    if (!_service.isMemoryCacheReady) {
      await load();
    }
  }

  Future<void> undoDelete() async {
    final deleted = state.lastDeleted;
    if (deleted == null) return;
    _undoTimer?.cancel();
    emit(state.copyWith(clearLastDeleted: true));
    await _service.restore(deleted, bridgeService: _bridgeService);
    if (!_service.isMemoryCacheReady) {
      await load();
    }
  }

  void dismissUndo() {
    _undoTimer?.cancel();
    if (state.lastDeleted != null) {
      emit(state.copyWith(clearLastDeleted: true));
    }
  }

  @override
  Future<void> close() {
    _undoTimer?.cancel();
    unawaited(_changesSub?.cancel());
    return super.close();
  }
}
