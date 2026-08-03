import 'package:forge/core/domain/id.dart';

/// A selectable option for a filter dimension: a stable [id] and its localized
/// display [label] (R-SEARCH-006).
final class SearchFilterOption {
  const SearchFilterOption({required this.id, required this.label});

  final String id;
  final String label;

  @override
  bool operator ==(Object other) =>
      other is SearchFilterOption && other.id == id && other.label == label;

  @override
  int get hashCode => Object.hash(id, label);
}

/// Supplies the currently-available tag/goal/course options for the search
/// filter controls (R-SEARCH-006).
///
/// Only *available* items are returned — deleted or archived tags, goals, and
/// Learning Resources are excluded — so a picker never offers a dimension that
/// the engine would immediately drop. The search feature reads these projections
/// directly from the shared local generation, exactly as the filter engine
/// pushes its predicates against the owning fact tables.
abstract interface class SearchFilterOptionsSource {
  /// Available tags for [profileId], ordered by display name.
  Future<List<SearchFilterOption>> tags(ProfileId profileId);

  /// Available goals for [profileId], ordered by title.
  Future<List<SearchFilterOption>> goals(ProfileId profileId);

  /// Available Learning Resources (internal `course`) for [profileId], ordered
  /// by title.
  Future<List<SearchFilterOption>> courses(ProfileId profileId);
}
