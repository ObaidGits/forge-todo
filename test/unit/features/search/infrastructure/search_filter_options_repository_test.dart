/// Tests for [SearchFilterOptionsRepository] over a real in-memory Drift DB
/// (R-SEARCH-006, R-SEARCH-003).
///
/// Only *available* tags/goals/Learning Resources are returned — deleted or
/// archived rows are excluded — and results are ordered by display label then
/// id. Reads run entirely locally against the schema database.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/infrastructure/search_filter_options_repository.dart';

import '../../../../database/schema/schema_test_database.dart';
import '../../../../database/tasks/task_test_support.dart';

void main() {
  late ForgeSchemaDatabase db;
  late ProfileId profileId;
  late SearchFilterOptionsRepository repository;

  const String area = 'area-1';

  setUp(() async {
    db = openSchemaDatabase();
    final String profile = await insertProfile(db);
    await insertLifeArea(db, profile, id: area);
    profileId = ProfileId(profile);
    repository = SearchFilterOptionsRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertTagRow(
    String id,
    String displayName, {
    int? archivedAtUtc,
    int? deletedAtUtc,
  }) async {
    await db.customStatement(
      'INSERT INTO tags '
      '(id, profile_id, normalized_name, display_name, archived_at_utc, '
      'deleted_at_utc, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, 0, 0)',
      <Object?>[
        id,
        profileId.value,
        // Keep normalized_name unique per row: the schema enforces
        // UNIQUE(profile_id, normalized_name) on non-deleted tags.
        '${displayName.toLowerCase()}-$id',
        displayName,
        archivedAtUtc,
        deletedAtUtc,
      ],
    );
  }

  Future<void> insertGoalRow(
    String id,
    String title, {
    int? archivedAtUtc,
    int? deletedAtUtc,
  }) async {
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, status, progress_mode, '
      'archived_at_utc, deleted_at_utc, rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'active', 'derived', ?, ?, 'm', 0, 0)",
      <Object?>[id, profileId.value, area, title, archivedAtUtc, deletedAtUtc],
    );
  }

  Future<void> insertCourseRow(
    String id,
    String title, {
    String status = 'active',
    int? deletedAtUtc,
  }) async {
    await db.customStatement(
      'INSERT INTO courses '
      '(id, profile_id, life_area_id, title, resource_type, status, '
      'progress_mode, deleted_at_utc, rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'course', ?, 'derived', ?, 'm', 0, 0)",
      <Object?>[id, profileId.value, area, title, status, deletedAtUtc],
    );
  }

  group('tags', () {
    test(
      'returns only available tags ordered by display name then id',
      () async {
        await insertTagRow('t-b', 'Work');
        await insertTagRow('t-a', 'Admin');
        await insertTagRow('t-arch', 'Archived', archivedAtUtc: 10);
        await insertTagRow('t-del', 'Deleted', deletedAtUtc: 10);

        final List<SearchFilterOption> options = await repository.tags(
          profileId,
        );

        expect(options, const <SearchFilterOption>[
          SearchFilterOption(id: 't-a', label: 'Admin'),
          SearchFilterOption(id: 't-b', label: 'Work'),
        ]);
      },
    );

    test('breaks display-name ties by id ascending', () async {
      await insertTagRow('t-2', 'Same');
      await insertTagRow('t-1', 'Same');

      final List<SearchFilterOption> options = await repository.tags(profileId);

      expect(options.map((SearchFilterOption o) => o.id).toList(), <String>[
        't-1',
        't-2',
      ]);
    });

    test('returns an empty list when no tags exist', () async {
      expect(await repository.tags(profileId), isEmpty);
    });

    test('excludes tags owned by another profile', () async {
      final String other = await insertProfile(
        db,
        id: 'profile-2',
        isActive: false,
      );
      await db.customStatement(
        'INSERT INTO tags '
        '(id, profile_id, normalized_name, display_name, created_at_utc, '
        'updated_at_utc) VALUES (?, ?, ?, ?, 0, 0)',
        <Object?>['t-other', other, 'other', 'Other'],
      );
      await insertTagRow('t-mine', 'Mine');

      final List<SearchFilterOption> options = await repository.tags(profileId);
      expect(options.map((SearchFilterOption o) => o.id).toList(), <String>[
        't-mine',
      ]);
    });
  });

  group('goals', () {
    test('returns only available goals ordered by title then id', () async {
      await insertGoalRow('g-b', 'Build');
      await insertGoalRow('g-a', 'Achieve');
      await insertGoalRow('g-arch', 'Archived', archivedAtUtc: 5);
      await insertGoalRow('g-del', 'Deleted', deletedAtUtc: 5);

      final List<SearchFilterOption> options = await repository.goals(
        profileId,
      );

      expect(options, const <SearchFilterOption>[
        SearchFilterOption(id: 'g-a', label: 'Achieve'),
        SearchFilterOption(id: 'g-b', label: 'Build'),
      ]);
    });

    test('returns an empty list when no goals exist', () async {
      expect(await repository.goals(profileId), isEmpty);
    });
  });

  group('courses (Learning Resources)', () {
    test(
      'returns only non-archived, non-deleted courses ordered by title',
      () async {
        await insertCourseRow('c-b', 'Beta');
        await insertCourseRow('c-a', 'Alpha');
        await insertCourseRow('c-arch', 'Zeta', status: 'archived');
        await insertCourseRow('c-del', 'Gamma', deletedAtUtc: 3);

        final List<SearchFilterOption> options = await repository.courses(
          profileId,
        );

        expect(options, const <SearchFilterOption>[
          SearchFilterOption(id: 'c-a', label: 'Alpha'),
          SearchFilterOption(id: 'c-b', label: 'Beta'),
        ]);
      },
    );

    test('a non-archived status other than active is still returned', () async {
      // The predicate is `status <> 'archived'`, so a 'completed' course is
      // still an available filter option.
      await insertCourseRow('c-done', 'Done', status: 'completed');

      final List<SearchFilterOption> options = await repository.courses(
        profileId,
      );
      expect(options.map((SearchFilterOption o) => o.id).toList(), <String>[
        'c-done',
      ]);
    });

    test('returns an empty list when no courses exist', () async {
      expect(await repository.courses(profileId), isEmpty);
    });
  });
}
