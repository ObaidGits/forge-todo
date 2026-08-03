import 'package:forge/features/search/domain/search_date_range.dart';

/// A persisted, recallable search filter (R-SEARCH-002 "support filters";
/// R-SEARCH-006 additional filter dimensions).
///
/// A saved filter captures a query string, the set of entity [types] the user
/// scoped the search to, and — since R-SEARCH-006 — the additional filter
/// dimensions: [tagIds] (OR within the tag dimension), a [goalId], a [courseId]
/// (a Learning Resource, internal `course`), and an inclusive [dateRange]. All
/// dimensions combine with AND across dimensions and with the query/type
/// filters. It is a local preference value reconstructed from durable storage,
/// so saved searches survive restarts and are available offline (R-GEN-001).
final class SavedSearchFilter {
  const SavedSearchFilter({
    required this.id,
    required this.name,
    required this.query,
    required this.types,
    this.tagIds = const <String>{},
    this.goalId,
    this.courseId,
    this.dateRange,
  });

  final String id;
  final String name;
  final String query;

  /// The entity-type discriminators the search is scoped to. An empty set means
  /// "all types".
  final Set<String> types;

  /// The tag ids the search is filtered by, combined with OR within the tag
  /// dimension (R-SEARCH-006). An empty set means the tag dimension is unapplied.
  final Set<String> tagIds;

  /// The goal the search is scoped to, or null when the goal dimension is
  /// unapplied (R-SEARCH-006).
  final String? goalId;

  /// The Learning Resource (internal `course`) the search is scoped to, or null
  /// when the course dimension is unapplied (R-SEARCH-006).
  final String? courseId;

  /// The inclusive date range the search is filtered by, or null when the date
  /// dimension is unapplied (R-SEARCH-006).
  final SearchDateRange? dateRange;

  SavedSearchFilter copyWith({
    String? name,
    String? query,
    Set<String>? types,
    Set<String>? tagIds,
    String? goalId,
    String? courseId,
    SearchDateRange? dateRange,
  }) => SavedSearchFilter(
    id: id,
    name: name ?? this.name,
    query: query ?? this.query,
    types: types ?? this.types,
    tagIds: tagIds ?? this.tagIds,
    goalId: goalId ?? this.goalId,
    courseId: courseId ?? this.courseId,
    dateRange: dateRange ?? this.dateRange,
  );

  @override
  bool operator ==(Object other) =>
      other is SavedSearchFilter &&
      other.id == id &&
      other.name == name &&
      other.query == query &&
      _setEquals(other.types, types) &&
      _setEquals(other.tagIds, tagIds) &&
      other.goalId == goalId &&
      other.courseId == courseId &&
      other.dateRange == dateRange;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    query,
    Object.hashAllUnordered(types),
    Object.hashAllUnordered(tagIds),
    goalId,
    courseId,
    dateRange,
  );

  static bool _setEquals(Set<String> a, Set<String> b) =>
      a.length == b.length && a.containsAll(b);
}
