import '../../../services/prompt_history_service.dart';

class PromptHistoryState {
  final List<PromptHistoryEntry> prompts;
  final PromptSortOrder sortOrder;
  final bool isLoading;
  final bool hasLoadedInitial;
  final bool hasMore;
  final int? totalCount;
  final PromptHistoryFilters filters;
  final bool filtersExpanded;

  /// Text typed into the search field; narrows [prompts].
  final String query;

  /// Most recently deleted prompt, kept briefly to allow instant Undo.
  final PromptHistoryEntry? lastDeleted;

  const PromptHistoryState({
    this.prompts = const [],
    this.sortOrder = PromptSortOrder.frequency,
    this.isLoading = false,
    this.hasLoadedInitial = false,
    this.hasMore = true,
    this.totalCount,
    this.filters = const PromptHistoryFilters(),
    this.filtersExpanded = false,
    this.query = '',
    this.lastDeleted,
  });

  PromptHistoryState copyWith({
    List<PromptHistoryEntry>? prompts,
    PromptSortOrder? sortOrder,
    bool? isLoading,
    bool? hasLoadedInitial,
    bool? hasMore,
    int? totalCount,
    bool clearTotalCount = false,
    PromptHistoryFilters? filters,
    bool? filtersExpanded,
    String? query,
    PromptHistoryEntry? lastDeleted,
    bool clearLastDeleted = false,
  }) {
    return PromptHistoryState(
      prompts: prompts ?? this.prompts,
      sortOrder: sortOrder ?? this.sortOrder,
      isLoading: isLoading ?? this.isLoading,
      hasLoadedInitial: hasLoadedInitial ?? this.hasLoadedInitial,
      hasMore: hasMore ?? this.hasMore,
      totalCount: clearTotalCount ? null : (totalCount ?? this.totalCount),
      filters: filters ?? this.filters,
      filtersExpanded: filtersExpanded ?? this.filtersExpanded,
      query: query ?? this.query,
      lastDeleted: clearLastDeleted ? null : (lastDeleted ?? this.lastDeleted),
    );
  }
}
