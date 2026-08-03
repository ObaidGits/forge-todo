import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/search_filter_options.dart';

/// Drift-backed [SearchFilterOptionsSource] over the active local generation
/// (R-SEARCH-006).
///
/// Returns only *available* tags/goals/Learning Resources — deleted or archived
/// rows are excluded — so the filter controls never offer a dimension the
/// engine would drop. Reads run entirely locally, so options are available
/// offline (R-SEARCH-003).
final class SearchFilterOptionsRepository implements SearchFilterOptionsSource {
  SearchFilterOptionsRepository(this._db);

  final ForgeSchemaDatabase _db;

  @override
  Future<List<SearchFilterOption>> tags(ProfileId profileId) => _query(
    'SELECT id, display_name AS label FROM tags '
    'WHERE profile_id = ? AND deleted_at_utc IS NULL '
    'AND archived_at_utc IS NULL '
    'ORDER BY display_name ASC, id ASC',
    profileId,
  );

  @override
  Future<List<SearchFilterOption>> goals(ProfileId profileId) => _query(
    'SELECT id, title AS label FROM goals '
    'WHERE profile_id = ? AND deleted_at_utc IS NULL '
    'AND archived_at_utc IS NULL '
    'ORDER BY title ASC, id ASC',
    profileId,
  );

  @override
  Future<List<SearchFilterOption>> courses(ProfileId profileId) => _query(
    'SELECT id, title AS label FROM courses '
    "WHERE profile_id = ? AND deleted_at_utc IS NULL AND status <> 'archived' "
    'ORDER BY title ASC, id ASC',
    profileId,
  );

  Future<List<SearchFilterOption>> _query(
    String sql,
    ProfileId profileId,
  ) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          sql,
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    return rows
        .map(
          (QueryRow r) => SearchFilterOption(
            id: r.data['id'] as String,
            label: r.data['label'] as String,
          ),
        )
        .toList(growable: false);
  }
}
