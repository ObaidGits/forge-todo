/// Wave 13 completion property suite — search-filter composition.
///
/// A generative property test over the real Drift-backed R-SEARCH-006 filter
/// engine ([SearchReadRepository.searchFiltered]). Against a randomized dataset
/// it fires many random filter combinations and checks the result set against
/// an independent oracle of the documented composition semantics:
///
/// * **Tag OR within the dimension, AND across dimensions.** Selected tags
///   combine with OR; the tag/goal/course/date dimensions combine with AND.
/// * **Date is due-else-creation, inclusive.** A hit matches on its due date
///   when present, otherwise its creation date, within the inclusive range.
/// * **Dropped dimension behavior.** A referenced tag/goal/course that no
///   longer exists is dropped (not applied) and reported, and the search runs
///   as if that dimension were unset rather than failing.
/// * **Invalid range rejected.** A start-after-end range is rejected and no
///   query is run.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/infrastructure/search_read_repository.dart';

import '../../helpers/evidence.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';

EvidenceMetadata _evidence(int seed) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-SEARCH-FILTER-SEED$seed'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

const String _profile = 'profile-1';
const String _area = 'area-1';
const String _tagA = 'tag-a';
const String _tagB = 'tag-b';
const String _tagMissing = 'tag-missing';
const String _goal = 'goal-g';
const String _goalMissing = 'goal-missing';
const String _course = 'course-c';
const String _courseMissing = 'course-missing';
const Set<String> _existingTags = <String>{_tagA, _tagB};

// The inclusive June range used for the "valid date" filter.
final SearchDateRange _june = SearchDateRange(
  start: DateTime.utc(2024, 6, 1),
  end: DateTime.utc(2024, 6, 30),
);

final class _Task {
  _Task({
    required this.id,
    required this.tags,
    required this.linkedGoal,
    required this.linkedCourse,
    required this.dueDate,
    required this.createdAtUtc,
  });

  final String id;
  final Set<String> tags;
  final bool linkedGoal;
  final bool linkedCourse;
  final String? dueDate; // 'YYYY-MM-DD' or null
  final int createdAtUtc;

  /// The relevant instant used by the date filter: due (widened to UTC
  /// midnight) else creation.
  int get relevantMicros {
    if (dueDate != null) {
      final List<String> p = dueDate!.split('-');
      return DateTime.utc(
        int.parse(p[0]),
        int.parse(p[1]),
        int.parse(p[2]),
      ).microsecondsSinceEpoch;
    }
    return createdAtUtc;
  }
}

final class _Harness {
  _Harness._(this.db, this.engine);

  static Future<_Harness> open() async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    await insertProfile(db);
    await insertLifeArea(db, _profile, id: _area);
    await insertTag(db, _profile, id: _tagA, normalizedName: 'alpha');
    await insertTag(db, _profile, id: _tagB, normalizedName: 'beta');
    return _Harness._(db, SearchReadRepository(db));
  }

  final ForgeSchemaDatabase db;
  final SearchReadRepository engine;
  int _rowid = 1;

  Future<void> close() => db.close();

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

  Future<void> seedGoalAndCourse() async {
    // Titles deliberately omit the search term so the goal/course never appear
    // as text hits; only their linked tasks do.
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, status, progress_mode, '
      'rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'active', 'derived', 'm', 0, 0)",
      <Object?>[_goal, _profile, _area, 'Objective'],
    );
    await _seedDoc('goal', _goal, 'Objective');
    await db.customStatement(
      'INSERT INTO courses '
      '(id, profile_id, life_area_id, title, resource_type, status, '
      "progress_mode, rank, created_at_utc, updated_at_utc) "
      "VALUES (?, ?, ?, ?, 'course', 'active', 'derived', 'm', 0, 0)",
      <Object?>[_course, _profile, _area, 'Reading'],
    );
    await _seedDoc('learning_resource', _course, 'Reading');
  }

  Future<void> seedTask(_Task t) async {
    await db.customStatement(
      'INSERT INTO tasks '
      '(id, profile_id, life_area_id, title, status, priority, due_date, '
      'rank, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 'open', 'none', ?, 'm', ?, 0)",
      <Object?>[
        t.id,
        _profile,
        _area,
        '${t.id} item',
        t.dueDate,
        t.createdAtUtc,
      ],
    );
    await _seedDoc('task', t.id, '${t.id} item');
    for (final String tag in t.tags) {
      await db.customStatement(
        'INSERT INTO entity_tags '
        '(profile_id, entity_type, entity_id, tag_id, created_at_utc) '
        'VALUES (?, ?, ?, ?, 0)',
        <Object?>[_profile, 'task', t.id, tag],
      );
    }
    if (t.linkedGoal) {
      await _link('task', t.id, 'goal', _goal);
    }
    if (t.linkedCourse) {
      await _link('task', t.id, 'course', _course);
    }
  }

  Future<void> _link(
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

Set<String> _resultIds(FilteredSearchResults r) => <String>{
  for (final SearchResultGroup g in r.results.groups)
    for (final SearchHit h in g.hits) h.entityId,
};

void main() {
  for (final int seed in <int>[1, 5, 23, 99, 2024]) {
    testWithEvidence(
      _evidence(seed),
      'filtered search composition matches the oracle across random filter '
      'combinations (seed=$seed)',
      () async {
        final _Harness h = await _Harness.open();
        addTearDown(h.close);
        await h.seedGoalAndCourse();
        final Random rng = Random(seed);

        // Build a random dataset of ~7 tasks.
        final List<_Task> tasks = <_Task>[];
        final int count = 5 + rng.nextInt(4);
        for (int i = 0; i < count; i += 1) {
          final Set<String> tags = <String>{
            if (rng.nextBool()) _tagA,
            if (rng.nextBool()) _tagB,
          };
          final bool hasDue = rng.nextBool();
          final _Task t = _Task(
            id: 't$i',
            tags: tags,
            linkedGoal: rng.nextBool(),
            linkedCourse: rng.nextBool(),
            dueDate: hasDue
                ? '2024-06-${(1 + rng.nextInt(28)).toString().padLeft(2, '0')}'
                : null,
            createdAtUtc: DateTime.utc(
              2024,
              5 + rng.nextInt(3), // May..July
              1 + rng.nextInt(27),
            ).microsecondsSinceEpoch,
          );
          tasks.add(t);
          await h.seedTask(t);
        }

        // Fire many random filter combinations against the fixed dataset.
        for (int q = 0; q < 40; q += 1) {
          final Set<String> requestedTags = <String>{
            if (rng.nextBool()) _tagA,
            if (rng.nextBool()) _tagB,
            if (rng.nextInt(3) == 0) _tagMissing,
          };
          final String? goalId = switch (rng.nextInt(3)) {
            0 => null,
            1 => _goal,
            _ => _goalMissing,
          };
          final String? courseId = switch (rng.nextInt(3)) {
            0 => null,
            1 => _course,
            _ => _courseMissing,
          };
          final int dateChoice = rng.nextInt(3);
          final SearchDateRange? range = switch (dateChoice) {
            0 => null,
            1 => _june,
            _ => SearchDateRange(
              start: DateTime.utc(2024, 6, 30),
              end: DateTime.utc(2024, 6, 1),
            ),
          };

          final FilteredSearchResults r = await h.engine.searchFiltered(
            ProfileId(_profile),
            'item',
            filters: SearchFilters(
              tagIds: requestedTags,
              goalId: goalId,
              courseId: courseId,
              dateRange: range,
            ),
            limit: 100,
          );

          final String ctx = 'seed=$seed q=$q';

          // Invalid (start-after-end) range: rejected, no query run.
          if (dateChoice == 2) {
            expect(r.rejectedDateRange, isTrue, reason: '$ctx not rejected');
            expect(r.results.isEmpty, isTrue, reason: '$ctx not empty');
            continue;
          }

          // Dropped-dimension reporting.
          final bool droppedGoal = goalId == _goalMissing;
          final bool droppedCourse = courseId == _courseMissing;
          final Set<String> droppedTags = requestedTags.difference(
            _existingTags,
          );
          expect(r.droppedGoal, droppedGoal, reason: '$ctx droppedGoal');
          expect(r.droppedCourse, droppedCourse, reason: '$ctx droppedCourse');
          expect(r.droppedTagIds, droppedTags, reason: '$ctx droppedTagIds');

          // Effective (surviving) dimensions.
          final Set<String> effectiveTags = requestedTags.intersection(
            _existingTags,
          );
          final bool goalApplied = goalId == _goal;
          final bool courseApplied = courseId == _course;
          final bool dateApplied = dateChoice == 1;

          final Set<String> expected = <String>{
            for (final _Task t in tasks)
              if ((effectiveTags.isEmpty ||
                      t.tags.intersection(effectiveTags).isNotEmpty) &&
                  (!goalApplied || t.linkedGoal) &&
                  (!courseApplied || t.linkedCourse) &&
                  (!dateApplied ||
                      (t.relevantMicros >= _june.startMicrosInclusive &&
                          t.relevantMicros <= _june.endMicrosInclusive)))
                t.id,
          };

          expect(
            _resultIds(r),
            expected,
            reason:
                '$ctx tags=$requestedTags goal=$goalId course=$courseId '
                'dateApplied=$dateApplied',
          );
        }
      },
    );
  }
}
