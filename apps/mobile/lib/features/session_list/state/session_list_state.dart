import 'package:freezed_annotation/freezed_annotation.dart';

import '../../../models/messages.dart';
import 'recent_session_filters.dart';

part 'session_list_state.freezed.dart';

/// A recent-session filter uses the same persisted ID as its provider.
/// A null provider means all agents, including optional CLIs.
@immutable
final class ProviderFilter {
  const ProviderFilter(this.provider);

  final Provider? provider;
  String get name => provider?.value ?? 'all';

  static const all = ProviderFilter(null);
  static const claude = ProviderFilter(Provider.claude);
  static const codex = ProviderFilter(Provider.codex);
  static const antigravity = ProviderFilter(Provider.antigravity);

  static final values = List<ProviderFilter>.unmodifiable([
    all,
    ...Provider.values.map(ProviderFilter.new),
  ]);

  @override
  bool operator ==(Object other) =>
      other is ProviderFilter && other.provider == provider;

  @override
  int get hashCode => provider.hashCode;
}

/// Core state for the session list screen.
@freezed
abstract class SessionListState with _$SessionListState {
  const factory SessionListState({
    /// All sessions loaded from the server (including paginated results).
    @Default([]) List<RecentSession> sessions,

    /// Whether there are more sessions available on the server.
    @Default(false) bool hasMore,

    /// Loading more sessions (pagination).
    @Default(false) bool isLoadingMore,

    /// Initial loading (true until the first recent sessions response arrives).
    @Default(true) bool isInitialLoading,

    /// Client-side text search query (bound to the TextField, sent to server
    /// after debounce).
    @Default('') String searchQuery,

    /// Accumulated project paths from all loaded sessions + project history.
    /// Used for the "New Session" project picker.
    @Default({}) Set<String> accumulatedProjectPaths,

    /// Project paths collapsed by the user. Defaults to empty because project
    /// groups are expanded by default.
    @Default({}) Set<String> collapsedProjectPaths,

    /// Project paths currently loading an additional page.
    @Default({}) Set<String> loadingProjectPaths,

    /// Project paths known to have no more recent sessions to load.
    @Default({}) Set<String> exhaustedProjectPaths,

    /// Per-project number of recent sessions currently visible in the list.
    @Default({}) Map<String, int> projectSessionDisplayLimits,

    /// Stable keys for pinned sessions, shared through the Bridge.
    @Default({}) Set<String> pinnedSessionKeys,

    @Default(true) bool prioritizePinnedRecentSessions,

    /// Pinned project paths, shared through the Bridge.
    @Default({}) Set<String> pinnedProjectPaths,

    /// Provider filter applied server-side.
    @Default(ProviderFilter.all) ProviderFilter providerFilter,

    /// Named-only filter toggle. Applied server-side.
    @Default(false) bool namedOnly,

    @Default(false) bool runningManualOnly,

    /// Worker groups in Running that show every card, by group key.
    @Default({}) Set<String> expandedWorkerGroups,
    @Default(RecentOrigin.defaultOrigin) RecentOrigin recentOrigin,

    /// Projects (multi-select), period, pinned only and content search.
    /// Applied server-side; see docs/recent-sessions-filters.md.
    @Default(RecentSessionFilters()) RecentSessionFilters filters,

    /// Include projects hidden on the Bridge (docs/hidden-projects.md).
    /// Temporary: not persisted.
    @Default(false) bool showHiddenProjects,
  }) = _SessionListState;
}
