import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/infrastructure/search_read_repository.dart';

import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';

/// Integration tests for the R-SEARCH-006 filter engine over the real Drift
/// schema: tag (OR within dimension), goal, Learning Resource (`course`), and
/// inclusive date range, pushed down as SQL predicates joined to
/// `search_documents` and the owning fact tables, combined with AND across
/// dimensions and with the existing text/type filters.
///
/// **Validates: Requirements R-SEARCH-006, R-SEARCH-002**
void main() {
  const String profile = 'profile-1';

  late _FilterHarness h;

  setUp(() async {
    h = await _FilterHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Future<Set<String>> ids(FilteredSearchResults r) async => <String>{
    for (final SearchHit hit in _hits(r.results)) hit.entityId,
  };

  test(
    'given tag dimension when two tags selected then matches either (OR)',
    () async {
      final String tagA = await insertTag(
        h.db,
        profile,
        id: 'tag-a',
        normalizedName: 'alpha',
      );
      final String tagB = await insertTag(
        h.db,
        profile,
        id: 'tag-b',
        normalizedName: 'beta',
      );
      await h.seedTask('t-a', 'alpha item');
      await h.seedTask('t-b', 'beta item');
      await h.seedTask('t-c', 'gamma item');
      await h.tagEntity('task', 't-a', tagA);
      await h.tagEntity('task', 't-b', tagB);

      final FilteredSearchResults one = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(tagIds: <String>{tagA}),
      );
      expect(await ids(one), <String>{'t-a'});

      final FilteredSearchResults both = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(tagIds: <String>{tagA, tagB}),
      );
      expect(await ids(both), <String>{'t-a', 't-b'});
    },
  );

  test(
    'given goal dimension then matches the goal and its linked entities',
    () async {
      final String goal = await h.seedGoal('g-1', 'linked item');
      await h.seedTask('t-a', 'alpha item');
      await h.seedTask('t-b', 'beta item');
      await h.link('task', 't-a', 'goal', goal);

      final FilteredSearchResults r = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(goalId: goal),
      );
      // The goal itself (self-match) and the linked task, never the unlinked one.
      expect(await ids(r), <String>{'g-1', 't-a'});
      expect(r.droppedGoal, isFalse);
    },
  );

  test(
    'given course dimension then matches the resource and its linked entities',
    () async {
      final String course = await h.seedCourse('c-1', 'course item');
      await h.seedTask('t-a', 'alpha item');
      await h.link('task', 't-a', 'course', course);

      final FilteredSearchResults r = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(courseId: course),
      );
      expect(await ids(r), <String>{'c-1', 't-a'});
      expect(r.droppedCourse, isFalse);
    },
  );

  test('given date range then matches on due date else creation date', () async {
    // Due on 2024-06-10 (date-only): inside June.
    await h.seedTask('t-due', 'due item', dueDate: '2024-06-10');
    // No due date; created 2024-05-01: outside June, matches on creation date.
    await h.seedTask(
      't-created',
      'created item',
      createdAtUtc: DateTime.utc(2024, 5, 1).microsecondsSinceEpoch,
    );

    final FilteredSearchResults r = await h.engine.searchFiltered(
      ProfileId(profile),
      'item',
      filters: SearchFilters(
        dateRange: SearchDateRange(
          start: DateTime.utc(2024, 6, 1),
          end: DateTime.utc(2024, 6, 30),
        ),
      ),
    );
    expect(await ids(r), <String>{'t-due'});
  });

  test('given multiple dimensions then combines with AND', () async {
    final String tagA = await insertTag(
      h.db,
      profile,
      id: 'tag-a',
      normalizedName: 'alpha',
    );
    final String goal = await h.seedGoal('g-1', 'goal item');
    await h.seedTask('t-both', 'both item');
    await h.seedTask('t-tag-only', 'tag only item');
    await h.tagEntity('task', 't-both', tagA);
    await h.tagEntity('task', 't-tag-only', tagA);
    await h.link('task', 't-both', 'goal', goal);

    final FilteredSearchResults r = await h.engine.searchFiltered(
      ProfileId(profile),
      'item',
      filters: SearchFilters(tagIds: <String>{tagA}, goalId: goal),
    );
    // Only the task carrying the tag AND linked to the goal (plus the goal
    // itself, which carries neither the tag nor a self-link, is excluded by the
    // tag dimension).
    expect(await ids(r), <String>{'t-both'});
  });

  test('given no filters then yields results as if unapplied', () async {
    await h.seedTask('t-a', 'alpha item');
    await h.seedTask('t-b', 'beta item');

    final FilteredSearchResults r = await h.engine.searchFiltered(
      ProfileId(profile),
      'item',
    );
    expect(await ids(r), <String>{'t-a', 't-b'});
  });

  test(
    'given start-after-end range then rejects and retains prior results',
    () async {
      await h.seedTask('t-a', 'alpha item');

      final FilteredSearchResults r = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(
          dateRange: SearchDateRange(
            start: DateTime.utc(2024, 6, 30),
            end: DateTime.utc(2024, 6, 1),
          ),
        ),
      );
      expect(r.rejectedDateRange, isTrue);
      expect(r.results.isEmpty, isTrue);
    },
  );

  test(
    'given a deleted/archived goal then drops the dimension and indicates it',
    () async {
      // A goal that exists but is archived is not available.
      final String goal = await h.seedGoal(
        'g-1',
        'archived goal item',
        archivedAtUtc: DateTime.utc(2024, 1, 1).microsecondsSinceEpoch,
      );
      await h.seedTask('t-a', 'alpha item');
      await h.link('task', 't-a', 'goal', goal);

      final FilteredSearchResults r = await h.engine.searchFiltered(
        ProfileId(profile),
        'item',
        filters: SearchFilters(goalId: goal),
      );
      // The goal dimension is dropped, so the search runs unconstrained rather
      // than failing: all matching docs are returned and the drop is reported.
      expect(r.droppedGoal, isTrue);
      expect(await ids(r), containsAll(<String>{'t-a'}));
    },
  );

  test('given a deleted tag then drops it from the tag dimension', () async {
    final String live = await insertTag(
      h.db,
      profile,
      id: 'tag-live',
      normalizedName: 'live',
    );
    // A tag id that no longer exists at all.
    const String missing = 'tag-missing';
    await h.seedTask('t-a', 'alpha item');
    await h.tagEntity('task', 't-a', live);

    final FilteredSearchResults r = await h.engine.searchFiltered(
      ProfileId(profile),
      'item',
      filters: SearchFilters(tagIds: <String>{live, missing}),
    );
    expect(r.droppedTagIds, <String>{missing});
    // The surviving tag still constrains the search.
    expect(await ids(r), <String>{'t-a'});
  });
}

List<SearchHit> _hits(SearchResults results) => <SearchHit>[
  for (final SearchResultGroup g in results.groups) ...g.hits,
];

/// Minimal Drift-backed harness that seeds search documents and their owning
/// fact rows directly, then exercises the real [SearchReadRepository] filter
/// engine.
final class _FilterHarness {
  _FilterHarness._(this.db, this.engine);

  static Future<_FilterHarness> open() async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    final String profile = await insertProfile(db);
    await insertLifeArea(db, profile, id: 'area-1');
    return _FilterHarness._(db, SearchReadRepository(db));
  }

  final ForgeSchemaDatabase db;
  final SearchReadRepository engine;

  static const String _profile = 'profile-1';
  static const String _area = 'area-1';
  int _rowid = 1;

  Future<void> close() => db.close();

  /// Seeds a searchable document (fts_rowids + search_documents + search_fts).
  Future<void> _seedDoc(String type, String id, String title) async {
    final int rowid = _rowid++;
    await db.customStatement(
      'INSERT INTO fts_rowids '
      '(profile_id, entity_type, entity_id, fts_rowid, created_at_utc) '
      'VALUES (?, ?, ?, ?, 0)',
      <Object?>[_profile, type, id, rowid],
    );
    await db.customStatement(
      'INSERT INTO search_documents '
      '(doc_rowid, profile_id, entity_type, entity_id, title, body, '
      'weight_version, title_weight, body_weight, source_revision, '
      'deleted, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, 1, 10.0, 1.0, 1, 0, 0)',
      <Object?>[rowid, _profile, type, id, title, ''],
    );
    await db.customStatement(
      'INSERT INTO search_fts(rowid, title, body) VALUES (?, ?, ?)',
      <Object?>[rowid, title, ''],
    );
  }

  Future<void> seedTask(
    String id,
    String title, {
    String? dueDate,
    int? createdAtUtc,
  }) async {
    await db.customStatement(
      'INSERT INTO tasks '
      '(id, profile_id, life_area_id, title, status, priority, due_date, '
      'rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'open', 'none', ?, 'm', ?, 0)",
      <Object?>[id, _profile, _area, title, dueDate, createdAtUtc ?? 0],
    );
    await _seedDoc('task', id, title);
  }

  Future<String> seedGoal(String id, String title, {int? archivedAtUtc}) async {
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, status, progress_mode, '
      'archived_at_utc, rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'active', 'derived', ?, 'm', 0, 0)",
      <Object?>[id, _profile, _area, title, archivedAtUtc],
    );
    await _seedDoc('goal', id, title);
    return id;
  }

  Future<String> seedCourse(String id, String title) async {
    await db.customStatement(
      'INSERT INTO courses '
      '(id, profile_id, life_area_id, title, resource_type, status, '
      "progress_mode, rank, created_at_utc, updated_at_utc) "
      "VALUES (?, ?, ?, ?, 'course', 'active', 'derived', 'm', 0, 0)",
      <Object?>[id, _profile, _area, title],
    );
    // A Learning Resource is `learning_resource` in the search index.
    await _seedDoc('learning_resource', id, title);
    return id;
  }

  Future<void> tagEntity(String type, String entityId, String tagId) async {
    await db.customStatement(
      'INSERT INTO entity_tags '
      '(profile_id, entity_type, entity_id, tag_id, created_at_utc) '
      'VALUES (?, ?, ?, ?, 0)',
      <Object?>[_profile, type, entityId, tagId],
    );
  }

  Future<void> link(
    String fromType,
    String fromId,
    String toType,
    String toId,
  ) async {
    await db.customStatement(
      'INSERT INTO entity_links '
      '(id, profile_id, from_type, from_id, relation, to_type, to_id, rank, '
      'created_at_utc) '
      "VALUES (?, ?, ?, ?, 'reference', ?, ?, 'm', 0)",
      <Object?>['link-$fromId-$toId', _profile, fromType, fromId, toType, toId],
    );
  }
}
