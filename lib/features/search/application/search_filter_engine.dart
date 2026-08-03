import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/domain/search_document.dart';

/// The active additional filter dimensions applied on top of the full-text
/// query and type filters (R-SEARCH-006).
///
/// Every dimension is optional; an unapplied dimension is `null`/empty and does
/// not constrain results (R-SEARCH-006 "clearing a dimension yields results as
/// if it were unapplied"). Applied dimensions combine with AND across
/// dimensions; within the tag dimension the selected [tagIds] combine with OR.
final class SearchFilters {
  const SearchFilters({
    this.tagIds = const <String>{},
    this.goalId,
    this.courseId,
    this.dateRange,
  });

  /// The "no filters applied" value.
  static const SearchFilters none = SearchFilters();

  /// Selected tag ids, OR within the tag dimension. Empty means unapplied.
  final Set<String> tagIds;

  /// Selected goal id, or null when unapplied.
  final String? goalId;

  /// Selected Learning Resource (internal `course`) id, or null when unapplied.
  final String? courseId;

  /// Inclusive date range, or null when unapplied.
  final SearchDateRange? dateRange;

  /// Whether no dimension is applied at all — the caller can then take the
  /// plain [SearchService.search] path.
  bool get isEmpty =>
      tagIds.isEmpty && goalId == null && courseId == null && dateRange == null;

  bool get isNotEmpty => !isEmpty;

  SearchFilters copyWith({
    Set<String>? tagIds,
    Object? goalId = _sentinel,
    Object? courseId = _sentinel,
    Object? dateRange = _sentinel,
  }) => SearchFilters(
    tagIds: tagIds ?? this.tagIds,
    goalId: goalId == _sentinel ? this.goalId : goalId as String?,
    courseId: courseId == _sentinel ? this.courseId : courseId as String?,
    dateRange: dateRange == _sentinel
        ? this.dateRange
        : dateRange as SearchDateRange?,
  );

  static const Object _sentinel = Object();
}

/// The outcome of a filtered search (R-SEARCH-006).
///
/// Beyond the grouped [results], it reports the two non-fatal conditions the UI
/// must surface honestly: an invalid (start-after-end) date range that was
/// [rejectedDateRange] rather than applied, and any filter dimension that was
/// [droppedGoal]/[droppedCourse]/[droppedTagIds] because the referenced
/// goal/course/tag no longer exists (deleted or archived). A dropped dimension
/// does not fail the search — it is simply not applied and reported so the
/// surface can indicate the item is no longer available.
final class FilteredSearchResults {
  const FilteredSearchResults({
    required this.results,
    this.rejectedDateRange = false,
    this.droppedGoal = false,
    this.droppedCourse = false,
    this.droppedTagIds = const <String>{},
  });

  /// Results with a rejected date range: signals the caller to retain the
  /// previously displayed results unchanged (R-SEARCH-006).
  static const FilteredSearchResults invalidRange = FilteredSearchResults(
    results: SearchResults.empty,
    rejectedDateRange: true,
  );

  final SearchResults results;

  /// True when the requested date range was start-after-end and therefore not
  /// applied; the caller retains its previous results.
  final bool rejectedDateRange;

  /// True when the requested goal no longer exists and the goal dimension was
  /// dropped from the query.
  final bool droppedGoal;

  /// True when the requested course no longer exists and the course dimension
  /// was dropped from the query.
  final bool droppedCourse;

  /// The subset of requested tag ids that no longer exist and were dropped from
  /// the tag dimension.
  final Set<String> droppedTagIds;

  /// Whether any referenced dimension was dropped as no-longer-available.
  bool get anyDropped =>
      droppedGoal || droppedCourse || droppedTagIds.isNotEmpty;
}

/// Application query facade for filtered global search (R-SEARCH-006).
///
/// This extends the plain [SearchService.search] contract with the additional
/// tag/goal/course/date dimensions. The Drift-backed implementation pushes
/// every dimension down as SQL predicates joined to `search_documents` and the
/// owning fact tables (never unbounded in-memory post-filtering), so the
/// R-SEARCH-003 ≤150 ms p95 latency budget still holds with filters applied.
abstract interface class SearchFilterEngine {
  /// Searches within [profileId] for [query], optionally restricted to [types]
  /// and further constrained by [filters].
  ///
  /// [prefix] enables as-you-type matching on the final token; [limit] bounds
  /// the number of hits scored. A referenced goal/course/tag that no longer
  /// exists is dropped from the query and reported; an invalid date range is
  /// rejected (see [FilteredSearchResults]).
  Future<FilteredSearchResults> searchFiltered(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    SearchFilters filters,
    bool prefix,
    int limit,
  });
}
