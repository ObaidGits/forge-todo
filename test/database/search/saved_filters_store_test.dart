import 'package:drift/drift.dart' hide isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/infrastructure/settings_saved_filters_store.dart';

import '../schema/schema_test_database.dart';

/// Persistence tests for saved search filters: a saved filter persists the
/// selected dimensions (tag/goal/course/date) alongside its query and types,
/// survives a reload, and a pre-Wave-13 (v1) record without those dimensions
/// still decodes (non-regression).
///
/// **Validates: Requirements R-SEARCH-006, R-SEARCH-002**
void main() {
  late ForgeSchemaDatabase db;
  late ProfileId profile;
  late SettingsSavedFiltersStore store;

  setUp(() async {
    db = openSchemaDatabase();
    profile = ProfileId(await insertProfile(db));
    store = SettingsSavedFiltersStore(db, const _FixedClock());
  });

  tearDown(() async {
    await db.close();
  });

  test('given a missing value then load returns empty', () async {
    expect(await store.load(profile), isEmpty);
  });

  test(
    'given all dimensions when saved then they round-trip on reload',
    () async {
      final SavedSearchFilter filter = SavedSearchFilter(
        id: 'f-1',
        name: 'Q2 study',
        query: 'exam',
        types: <String>{'task', 'note'},
        tagIds: <String>{'tag-a', 'tag-b'},
        goalId: 'goal-1',
        courseId: 'course-1',
        dateRange: SearchDateRange(
          start: DateTime.utc(2024, 4, 1),
          end: DateTime.utc(2024, 6, 30),
        ),
      );

      await store.save(profile, <SavedSearchFilter>[filter]);
      final List<SavedSearchFilter> loaded = await store.load(profile);

      expect(loaded.length, 1);
      final SavedSearchFilter got = loaded.single;
      expect(got.id, 'f-1');
      expect(got.name, 'Q2 study');
      expect(got.query, 'exam');
      expect(got.types, <String>{'task', 'note'});
      expect(got.tagIds, <String>{'tag-a', 'tag-b'});
      expect(got.goalId, 'goal-1');
      expect(got.courseId, 'course-1');
      expect(got.dateRange, filter.dateRange);
    },
  );

  test(
    'given a filter without dimensions then it persists as unapplied',
    () async {
      const SavedSearchFilter filter = SavedSearchFilter(
        id: 'f-2',
        name: 'All tasks',
        query: 'todo',
        types: <String>{'task'},
      );

      await store.save(profile, <SavedSearchFilter>[filter]);
      final SavedSearchFilter got = (await store.load(profile)).single;

      expect(got.tagIds, isEmpty);
      expect(got.goalId, isNull);
      expect(got.courseId, isNull);
      expect(got.dateRange, isNull);
    },
  );

  test(
    'given a legacy v1 record then it decodes with empty dimensions',
    () async {
      // Simulate a record written before Wave 13: only query/types, no
      // tag/goal/course/date keys.
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
        <Object?>[
          profile.value,
          'search.saved_filters.v1',
          '[{"id":"legacy","name":"Legacy","query":"old","types":["note"]}]',
        ],
      );

      final SavedSearchFilter got = (await store.load(profile)).single;
      expect(got.id, 'legacy');
      expect(got.query, 'old');
      expect(got.types, <String>{'note'});
      expect(got.tagIds, isEmpty);
      expect(got.goalId, isNull);
      expect(got.courseId, isNull);
      expect(got.dateRange, isNull);
    },
  );

  test('given a subsequent save then it replaces the prior value', () async {
    await store.save(profile, const <SavedSearchFilter>[
      SavedSearchFilter(id: 'a', name: 'A', query: 'a', types: <String>{}),
    ]);
    await store.save(profile, const <SavedSearchFilter>[
      SavedSearchFilter(id: 'b', name: 'B', query: 'b', types: <String>{}),
    ]);

    final List<SavedSearchFilter> loaded = await store.load(profile);
    expect(loaded.map((SavedSearchFilter f) => f.id), <String>['b']);

    // Exactly one settings row is kept for the key (idempotent upsert).
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM settings WHERE profile_id = ? '
          'AND setting_key = ?',
          variables: <Variable<Object>>[
            Variable<String>(profile.value),
            const Variable<String>('search.saved_filters.v1'),
          ],
        )
        .get();
    expect(rows.single.data['n'], 1);
  });
}

final class _FixedClock implements Clock {
  const _FixedClock();
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 9);
  @override
  String timezoneId() => 'UTC';
}
