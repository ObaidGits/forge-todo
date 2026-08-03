import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/saved_filters_store.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/application/search_service.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/domain/search_document.dart';

// ---------------------------------------------------------------------------
// Composition seams. Defaults keep the running app safe and honest before the
// encrypted runtime is wired; the composition root and tests override them. The
// search feature owns its own seams so it never imports another feature's
// presentation or infrastructure (design.md §4).
// ---------------------------------------------------------------------------

/// The active local profile, or null when no generation is open yet.
final Provider<ProfileId?> searchProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// The unified search query facade. Null until wired.
final Provider<SearchService?> searchServiceProvider = Provider<SearchService?>(
  (Ref ref) => null,
);

/// The filtered-search engine (R-SEARCH-006). Null until wired; when absent the
/// UI falls back to the plain [searchServiceProvider] with no filter controls.
final Provider<SearchFilterEngine?> searchFilterEngineProvider =
    Provider<SearchFilterEngine?>((Ref ref) => null);

/// Supplies the available tag/goal/course filter options (R-SEARCH-006). Null
/// until wired.
final Provider<SearchFilterOptionsSource?> searchFilterOptionsProvider =
    Provider<SearchFilterOptionsSource?>((Ref ref) => null);

/// The durable saved-filters store. Null until wired.
final Provider<SavedFiltersStore?> savedFiltersStoreProvider =
    Provider<SavedFiltersStore?>((Ref ref) => null);

/// Whether the search stack is wired at all (used for the empty/unavailable
/// distinction in the UI).
final Provider<bool> searchConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(searchProfileProvider) != null &&
      ref.watch(searchServiceProvider) != null;
});

/// Whether the R-SEARCH-006 filter dimensions are available (engine + options
/// source wired). When false the filter bar is hidden entirely.
final Provider<bool> searchFiltersAvailableProvider = Provider<bool>((Ref ref) {
  return ref.watch(searchFilterEngineProvider) != null &&
      ref.watch(searchFilterOptionsProvider) != null;
});

// ---------------------------------------------------------------------------
// Query + type-filter state (R-SEARCH-002).
// ---------------------------------------------------------------------------

/// The current free-text query. A [Notifier] rather than a raw state provider
/// so applying a saved filter and typing share one authority.
final class SearchQueryController extends Notifier<String> {
  @override
  String build() => '';

  void set(String value) => state = value;
  void clear() => state = '';
}

final NotifierProvider<SearchQueryController, String> searchQueryProvider =
    NotifierProvider<SearchQueryController, String>(SearchQueryController.new);

/// The set of entity types the search is scoped to; empty means "all types".
final class SearchTypesController extends Notifier<Set<String>> {
  @override
  Set<String> build() => <String>{};

  void toggle(String type) {
    final Set<String> next = <String>{...state};
    if (!next.remove(type)) {
      next.add(type);
    }
    state = next;
  }

  void set(Set<String> types) => state = <String>{...types};
  void clear() => state = <String>{};
}

final NotifierProvider<SearchTypesController, Set<String>> searchTypesProvider =
    NotifierProvider<SearchTypesController, Set<String>>(
      SearchTypesController.new,
    );

// ---------------------------------------------------------------------------
// R-SEARCH-006 filter-dimension state (tag / goal / course / date).
// ---------------------------------------------------------------------------

/// Selected tag ids, OR within the tag dimension (R-SEARCH-006). Empty means
/// the tag dimension is unapplied.
final class SearchTagFilterController extends Notifier<Set<String>> {
  @override
  Set<String> build() => <String>{};

  void toggle(String tagId) {
    final Set<String> next = <String>{...state};
    if (!next.remove(tagId)) {
      next.add(tagId);
    }
    state = next;
  }

  void set(Set<String> tagIds) => state = <String>{...tagIds};
  void clear() => state = <String>{};
}

final NotifierProvider<SearchTagFilterController, Set<String>>
searchTagFilterProvider =
    NotifierProvider<SearchTagFilterController, Set<String>>(
      SearchTagFilterController.new,
    );

/// The selected goal id, or null when the goal dimension is unapplied.
final class SearchGoalFilterController extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? goalId) => state = goalId;
  void clear() => state = null;
}

final NotifierProvider<SearchGoalFilterController, String?>
searchGoalFilterProvider =
    NotifierProvider<SearchGoalFilterController, String?>(
      SearchGoalFilterController.new,
    );

/// The selected Learning Resource (`course`) id, or null when unapplied.
final class SearchCourseFilterController extends Notifier<String?> {
  @override
  String? build() => null;

  void set(String? courseId) => state = courseId;
  void clear() => state = null;
}

final NotifierProvider<SearchCourseFilterController, String?>
searchCourseFilterProvider =
    NotifierProvider<SearchCourseFilterController, String?>(
      SearchCourseFilterController.new,
    );

/// The selected inclusive date range, or null when the date dimension is
/// unapplied.
final class SearchDateFilterController extends Notifier<SearchDateRange?> {
  @override
  SearchDateRange? build() => null;

  void set(SearchDateRange? range) => state = range;
  void clear() => state = null;
}

final NotifierProvider<SearchDateFilterController, SearchDateRange?>
searchDateFilterProvider =
    NotifierProvider<SearchDateFilterController, SearchDateRange?>(
      SearchDateFilterController.new,
    );

/// The composed active [SearchFilters] from the four dimension controllers.
final Provider<SearchFilters> searchFiltersProvider = Provider<SearchFilters>((
  Ref ref,
) {
  return SearchFilters(
    tagIds: ref.watch(searchTagFilterProvider),
    goalId: ref.watch(searchGoalFilterProvider),
    courseId: ref.watch(searchCourseFilterProvider),
    dateRange: ref.watch(searchDateFilterProvider),
  );
});

/// Clears every applied filter dimension in one call (R-SEARCH-006 "clearing a
/// dimension yields results as if it were unapplied").
void clearAllSearchFilters(WidgetRef ref) {
  ref.read(searchTagFilterProvider.notifier).clear();
  ref.read(searchGoalFilterProvider.notifier).clear();
  ref.read(searchCourseFilterProvider.notifier).clear();
  ref.read(searchDateFilterProvider.notifier).clear();
}

// ---------------------------------------------------------------------------
// Filter option sources (R-SEARCH-006).
// ---------------------------------------------------------------------------

final FutureProvider<List<SearchFilterOption>> searchTagOptionsProvider =
    FutureProvider<List<SearchFilterOption>>((Ref ref) async {
      final ProfileId? profile = ref.watch(searchProfileProvider);
      final SearchFilterOptionsSource? source = ref.watch(
        searchFilterOptionsProvider,
      );
      if (profile == null || source == null) {
        return const <SearchFilterOption>[];
      }
      return source.tags(profile);
    });

final FutureProvider<List<SearchFilterOption>> searchGoalOptionsProvider =
    FutureProvider<List<SearchFilterOption>>((Ref ref) async {
      final ProfileId? profile = ref.watch(searchProfileProvider);
      final SearchFilterOptionsSource? source = ref.watch(
        searchFilterOptionsProvider,
      );
      if (profile == null || source == null) {
        return const <SearchFilterOption>[];
      }
      return source.goals(profile);
    });

final FutureProvider<List<SearchFilterOption>> searchCourseOptionsProvider =
    FutureProvider<List<SearchFilterOption>>((Ref ref) async {
      final ProfileId? profile = ref.watch(searchProfileProvider);
      final SearchFilterOptionsSource? source = ref.watch(
        searchFilterOptionsProvider,
      );
      if (profile == null || source == null) {
        return const <SearchFilterOption>[];
      }
      return source.courses(profile);
    });

// ---------------------------------------------------------------------------
// Results (R-SEARCH-001, R-SEARCH-002, R-SEARCH-006).
// ---------------------------------------------------------------------------

/// The grouped results for the current query/type scope and filter dimensions.
/// Reads run against the local index, so results are available offline
/// (R-SEARCH-003). An empty query yields no results without querying. When
/// filters are applied and the engine is wired, the filtered path pushes the
/// dimensions down as SQL predicates (R-SEARCH-006); otherwise the plain search
/// service is used.
final searchResultsProvider = FutureProvider.autoDispose<FilteredSearchResults>(
  (Ref ref) async {
    final ProfileId? profile = ref.watch(searchProfileProvider);
    final SearchService? service = ref.watch(searchServiceProvider);
    final String query = ref.watch(searchQueryProvider).trim();
    final Set<String> types = ref.watch(searchTypesProvider);
    if (profile == null || service == null || query.isEmpty) {
      return const FilteredSearchResults(results: SearchResults.empty);
    }

    final SearchFilters filters = ref.watch(searchFiltersProvider);
    final SearchFilterEngine? engine = ref.watch(searchFilterEngineProvider);
    if (engine != null && filters.isNotEmpty) {
      return engine.searchFiltered(
        profile,
        query,
        types: types.isEmpty ? null : types,
        filters: filters,
        prefix: true,
      );
    }

    final SearchResults results = await service.search(
      profile,
      query,
      types: types.isEmpty ? null : types,
      prefix: true,
    );
    return FilteredSearchResults(results: results);
  },
);

// The prior-valid-results region for invalid date ranges (`UXR-SAFE-003`) is
// retained by the Search screen's own state, so an invalid range keeps the
// previous results on screen without a shared provider round-trip.

// ---------------------------------------------------------------------------
// Saved filters (R-SEARCH-002 "support filters"; R-SEARCH-006 dimensions).
// ---------------------------------------------------------------------------

/// Loads and mutates the profile's saved search filters. Every change is
/// persisted durably before the list is refreshed (R-GEN-001).
final class SavedFiltersController
    extends AsyncNotifier<List<SavedSearchFilter>> {
  @override
  Future<List<SavedSearchFilter>> build() async {
    final ProfileId? profile = ref.watch(searchProfileProvider);
    final SavedFiltersStore? store = ref.watch(savedFiltersStoreProvider);
    if (profile == null || store == null) {
      return const <SavedSearchFilter>[];
    }
    return store.load(profile);
  }

  /// Saves the current query/types and filter dimensions under [name]. Returns
  /// false when the store is unavailable, the name is blank, or the name
  /// already exists.
  Future<bool> saveCurrent({
    required String name,
    required String query,
    required Set<String> types,
    SearchFilters filters = SearchFilters.none,
  }) async {
    final ProfileId? profile = ref.read(searchProfileProvider);
    final SavedFiltersStore? store = ref.read(savedFiltersStoreProvider);
    final String trimmed = name.trim();
    if (profile == null || store == null || trimmed.isEmpty) {
      return false;
    }
    final List<SavedSearchFilter> current = await future;
    final bool exists = current.any(
      (SavedSearchFilter f) => f.name.toLowerCase() == trimmed.toLowerCase(),
    );
    if (exists) {
      return false;
    }
    final List<SavedSearchFilter> next = <SavedSearchFilter>[
      ...current,
      SavedSearchFilter(
        id: _id(),
        name: trimmed,
        query: query,
        types: <String>{...types},
        tagIds: <String>{...filters.tagIds},
        goalId: filters.goalId,
        courseId: filters.courseId,
        dateRange: filters.dateRange,
      ),
    ];
    await store.save(profile, next);
    ref.invalidateSelf();
    return true;
  }

  Future<void> delete(String id) async {
    final ProfileId? profile = ref.read(searchProfileProvider);
    final SavedFiltersStore? store = ref.read(savedFiltersStoreProvider);
    if (profile == null || store == null) {
      return;
    }
    final List<SavedSearchFilter> current = await future;
    final List<SavedSearchFilter> next = current
        .where((SavedSearchFilter f) => f.id != id)
        .toList(growable: false);
    await store.save(profile, next);
    ref.invalidateSelf();
  }

  /// Applies [filter] to the live query/type scope and filter dimensions
  /// (R-SEARCH-002 recall, R-SEARCH-006). A referenced goal/course/tag that no
  /// longer exists is still applied here; the engine drops it at query time and
  /// reports it, so the surface can indicate it is no longer available.
  void apply(SavedSearchFilter filter) {
    ref.read(searchQueryProvider.notifier).set(filter.query);
    ref.read(searchTypesProvider.notifier).set(filter.types);
    ref.read(searchTagFilterProvider.notifier).set(filter.tagIds);
    ref.read(searchGoalFilterProvider.notifier).set(filter.goalId);
    ref.read(searchCourseFilterProvider.notifier).set(filter.courseId);
    ref.read(searchDateFilterProvider.notifier).set(filter.dateRange);
  }

  String _id() {
    final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
    final String salt = _random.nextInt(1 << 32).toRadixString(16);
    return 'filter-$micros-$salt';
  }
}

final AsyncNotifierProvider<SavedFiltersController, List<SavedSearchFilter>>
savedFiltersProvider =
    AsyncNotifierProvider<SavedFiltersController, List<SavedSearchFilter>>(
      SavedFiltersController.new,
    );

final Random _random = Random();
