/// Batch 3 — the learning remote appliers: `course`, `learning_item`,
/// `study_session`, and `study_session_event` (R-LEARN-001..005, R-FOCUS-005,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// Three different delete semantics live in this one feature, and mixing them up
/// is the failure this file guards against. A Learning Resource (internal
/// `courses`) is a user-authored document and is soft-deleted so it stays
/// recoverable. A `learning_item` is structural — removing a lesson from an
/// outline means it is gone — so it is physically deleted. A study session and its
/// lifecycle events are measurements of time the user actually spent, so a delete
/// is ignored entirely and a correction arrives as a new superseding version.
///
/// The constraints pinned:
///
///  * `courses` — `resource_type`, `status` and `progress_mode` enums, and the
///    paired rule that `manual` mode carries a per-mille value in 0..1000 while
///    `derived` carries none. The writer is `INSERT ... ON CONFLICT DO UPDATE`, so
///    a violation raises and aborts the whole pull page.
///  * `learning_items` — `item_type` enum, `duration_sec >= 0`, and
///    `parent_id <> id`.
///  * `study_sessions` — `ended_at_utc >= started_at_utc`, `duration_sec >= 0`,
///    `version >= 1`.
///  * `study_session_events` — `event_kind` enum.
///
/// The last three are written with `INSERT OR IGNORE`, which swallows NOT NULL and
/// CHECK violations silently: an unrepaired payload does not raise, the row just
/// never arrives and the study time disappears with nothing to explain it.
///
/// **Validates: Requirements R-LEARN-001, R-LEARN-002, R-LEARN-004, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _seedCourseId = 'course-seed';
const String _seedSessionId = 'sess-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-LEARNING-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-LEARN-004'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Career', 'career', 'a0'],
    );
    // Items and sessions are inherited-area children of a Learning Resource
    // through a composite foreign key; events are children of a session. Both
    // parents are seeded directly so each group's tests stand alone.
    await db.customStatement(
      'INSERT INTO courses '
      '(id, profile_id, life_area_id, title, resource_type, status, '
      'progress_mode, rank, revision, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Seed course', 'course', 'active', 'derived', 'a0', "
      '1, 0, 0)',
      <Object?>[_seedCourseId, _profileId, _areaId],
    );
    await db.customStatement(
      'INSERT INTO study_sessions '
      '(id, profile_id, course_id, logical_id, started_at_utc, '
      'ended_at_utc, duration_sec, version, is_current, created_at_utc) '
      "VALUES (?, ?, ?, 'logical-seed', 100, 200, 100, 1, 1, 0)",
      <Object?>[_seedSessionId, _profileId, _seedCourseId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: learningRepositoryFactories,
    );
    registry = RemoteApplierRegistry(
      learningRemoteAppliers(ProfileId(_profileId)),
    );
  });

  tearDown(() => db.close());

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  RemoteChange change({
    required String entityType,
    required String id,
    required Map<String, Object?> payload,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$entityType-$id-$serverSeq',
    entityType: entityType,
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    payload: payload,
  );

  Future<List<Map<String, Object?>>> query(String sql) async {
    final List<QueryRow> rows = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> courses() => query(
    'SELECT id, life_area_id, title, resource_type, source_uri, creator, '
    'status, progress_mode, manual_progress_permille, note_id, rank, '
    'revision, created_at_utc, updated_at_utc, deleted_at_utc FROM courses '
    "WHERE profile_id = ? AND id <> '$_seedCourseId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> items() => query(
    'SELECT id, course_id, parent_id, title, item_type, source_uri, '
    'duration_sec, completed_at_utc, rank, created_at_utc, updated_at_utc '
    'FROM learning_items WHERE profile_id = ? ORDER BY id',
  );

  Future<List<Map<String, Object?>>> sessions() => query(
    'SELECT id, course_id, logical_id, item_id, focus_session_id, '
    'started_at_utc, ended_at_utc, duration_sec, note, version, '
    'supersedes_id, is_current, created_at_utc FROM study_sessions '
    "WHERE profile_id = ? AND id <> '$_seedSessionId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> events() => query(
    'SELECT id, session_id, logical_id, command_id, event_kind, payload, '
    'payload_version, occurred_at_utc, supersedes_id '
    'FROM study_session_events WHERE profile_id = ? ORDER BY id',
  );

  // -------------------------------------------------------------------------
  // course
  // -------------------------------------------------------------------------

  Map<String, Object?> coursePayload({
    String id = 'course-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'life_area_id': _areaId,
    'title': 'Designing Data-Intensive Applications',
    'resource_type': 'book',
    'source_uri': 'https://example.test/ddia',
    'creator': 'Martin Kleppmann',
    'status': 'on_hold',
    'progress_mode': 'manual',
    'manual_permille': 420,
    'note_id': null,
    'rank': 'a2',
    'revision': 3,
    ...?overrides,
  };

  // Third in the on-device chain after `note` and `task`. `courses` carries a
  // composite FK onto `life_areas (profile_id, id)` that the applier wrote without
  // checking. Every other test here seeds `_areaId` in `setUp`, so the unguarded
  // path was never exercised.
  test(
    'a course whose life area has not arrived comes back deferred',
    () async {
      final List<RemoteChange> unresolved = await unitOfWork
          .transaction<List<RemoteChange>>(
            (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
              change(
                entityType: 'course',
                id: 'course-orphan',
                payload: coursePayload(
                  id: 'course-orphan',
                  overrides: <String, Object?>{
                    'life_area_id': 'area-not-yet-pulled',
                  },
                ),
              ),
            ]),
            origin: WriteOrigin.remoteApply,
          );

      expect(unresolved.single.entityId, 'course-orphan');
      expect(await courses(), isEmpty);
    },
  );

  RemoteChange courseChange({
    String id = 'course-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'course',
    id: id,
    payload: payload ?? coursePayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled course lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[courseChange(serverSeq: 17)]);

        final Map<String, Object?> row = (await courses()).single;
        expect(row['life_area_id'], _areaId);
        expect(row['title'], 'Designing Data-Intensive Applications');
        expect(row['resource_type'], 'book');
        expect(row['source_uri'], 'https://example.test/ddia');
        expect(row['creator'], 'Martin Kleppmann');
        expect(row['status'], 'on_hold');
        expect(row['progress_mode'], 'manual');
        expect(row['manual_progress_permille'], 420);
        expect(row['rank'], 'a2');
        expect(row['revision'], 3);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[courseChange(serverSeq: 46)]);

        final Map<String, Object?> row = (await courses()).single;
        // `updated_at_utc` orders the resource list index, so a local clock would
        // give the two devices different orderings for the same feed.
        expect(row['created_at_utc'], 46);
        expect(row['updated_at_utc'], 46);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange course = courseChange();

        await applyPage(<RemoteChange>[course]);
        final List<Map<String, Object?>> first = await courses();
        await applyPage(<RemoteChange>[course]);

        expect(await courses(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[courseChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          courseChange(
            serverSeq: 9,
            payload: coursePayload(
              overrides: <String, Object?>{
                'title': 'DDIA',
                'status': 'completed',
                'manual_permille': 1000,
                'creator': null,
                'revision': 4,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await courses()).single;
        expect(row['title'], 'DDIA');
        expect(row['status'], 'completed');
        expect(row['manual_progress_permille'], 1000);
        // Clearing an author on one device must clear it here; keeping the old
        // value would resurrect data the user deleted.
        expect(row['creator'], isNull);
        expect(row['updated_at_utc'], 9);
        expect(row['created_at_utc'], 2);
      },
    );
  });

  group('course table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('005'),
      'then an unknown resource type falls back to other',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            payload: coursePayload(
              overrides: <String, Object?>{'resource_type': 'podcast'},
            ),
          ),
        ]);

        // `other` exists precisely so an unrecognized kind has somewhere to go; the
        // raw value would raise on the CHECK and abort the page.
        expect((await courses()).single['resource_type'], 'other');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then an unknown status falls back to active',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            payload: coursePayload(
              overrides: <String, Object?>{'status': 'abandoned'},
            ),
          ),
        ]);

        expect((await courses()).single['status'], 'active');
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then an unknown progress mode falls back to derived and drops the value',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            payload: coursePayload(
              overrides: <String, Object?>{'progress_mode': 'weighted'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await courses()).single;
        // Derived recomputes from completed items instead of asserting a number
        // nobody entered.
        expect(row['progress_mode'], 'derived');
        expect(row['manual_progress_permille'], isNull);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a manual resource with no value starts at zero',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            payload: coursePayload(
              overrides: <String, Object?>{'manual_permille': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await courses()).single;
        // The paired CHECK requires a non-null value in manual mode.
        expect(row['progress_mode'], 'manual');
        expect(row['manual_progress_permille'], 0);
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a manual value outside zero to a thousand is clamped into range',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            id: 'course-over',
            payload: coursePayload(
              id: 'course-over',
              overrides: <String, Object?>{'manual_permille': 4000},
            ),
          ),
          courseChange(
            id: 'course-under',
            serverSeq: 11,
            payload: coursePayload(
              id: 'course-under',
              overrides: <String, Object?>{'manual_permille': -50},
            ),
          ),
        ]);

        expect(
          (await courses()).map(
            (Map<String, Object?> r) => r['manual_progress_permille'],
          ),
          unorderedEquals(<Object?>[1000, 0]),
        );
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a derived resource carrying a manual value drops it',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            payload: coursePayload(
              overrides: <String, Object?>{
                'progress_mode': 'derived',
                'manual_permille': 900,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await courses()).single;
        // A stale manual number stored alongside derived mode would be read as
        // authoritative progress the item list does not support.
        expect(row['progress_mode'], 'derived');
        expect(row['manual_progress_permille'], isNull);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a course with no area is skipped and the healthy change on the same '
      'page still applies',
      () async {
        await applyPage(<RemoteChange>[
          courseChange(
            id: 'broken',
            payload: <String, Object?>{'id': 'broken', 'title': 'No area'},
          ),
          courseChange(id: 'healthy', serverSeq: 12),
        ]);

        expect(
          (await courses()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[courseChange(serverSeq: 1)]);
        final RemoteChange death = courseChange(serverSeq: 6, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await courses();
        await applyPage(<RemoteChange>[death]);
        expect(await courses(), equals(buried));

        await applyPage(<RemoteChange>[courseChange(serverSeq: 14)]);

        // Study sessions reference the resource through a composite foreign key, so
        // the delete stays soft and the restore has to clear the marker.
        expect(buried.single['deleted_at_utc'], 6);
        expect((await courses()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // learning_item
  // -------------------------------------------------------------------------

  Map<String, Object?> itemPayload({
    String id = 'item-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'course_id': _seedCourseId,
    'parent_id': null,
    'title': 'Chapter 5 — Replication',
    'item_type': 'chapter',
    'source_uri': 'https://example.test/ddia/ch5',
    'duration_sec': 3600,
    'completed_at_utc': 1700000000,
    'rank': 'a4',
    ...?overrides,
  };

  RemoteChange itemChange({
    String id = 'item-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'learning_item',
    id: id,
    payload: payload ?? itemPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled learning_item lands on the device', () {
    testWithEvidence(
      _evidence('013'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 19)]);

        final Map<String, Object?> row = (await items()).single;
        expect(row['course_id'], _seedCourseId);
        expect(row['parent_id'], isNull);
        expect(row['title'], 'Chapter 5 — Replication');
        expect(row['item_type'], 'chapter');
        expect(row['source_uri'], 'https://example.test/ddia/ch5');
        expect(row['duration_sec'], 3600);
        expect(row['completed_at_utc'], 1700000000);
        expect(row['rank'], 'a4');
        expect(row['created_at_utc'], 19);
        expect(row['updated_at_utc'], 19);
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then a section and its child item apply in feed order',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            id: 'section',
            serverSeq: 1,
            payload: itemPayload(
              id: 'section',
              overrides: <String, Object?>{
                'title': 'Part II',
                'item_type': 'section',
              },
            ),
          ),
          itemChange(
            id: 'child',
            serverSeq: 2,
            payload: itemPayload(
              id: 'child',
              overrides: <String, Object?>{'parent_id': 'section'},
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await items();
        expect(written, hasLength(2));
        // Causality guarantees the order: a child cannot have been created before
        // its section on the originating device, and the feed preserves that
        // globally by server sequence.
        expect(
          written.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'child',
          )['parent_id'],
          'section',
        );
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange item = itemChange();

        await applyPage(<RemoteChange>[item]);
        final List<Map<String, Object?>> first = await items();
        await applyPage(<RemoteChange>[item]);

        expect(await items(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          itemChange(
            serverSeq: 40,
            payload: itemPayload(
              overrides: <String, Object?>{
                'title': 'Chapter 6',
                'duration_sec': 60,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await items()).single;
        // The writer is INSERT OR IGNORE by design: an item is created once and
        // structural changes arrive as a physical delete plus a new item, so a
        // second snapshot must not silently rewrite an outline entry.
        expect(row['title'], 'Chapter 5 — Replication');
        expect(row['duration_sec'], 3600);
        expect(row['created_at_utc'], 1);
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a tombstone hard-deletes the item and is idempotent',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 1)]);
        final RemoteChange death = itemChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await items();
        await applyPage(<RemoteChange>[death]);

        // An item has no `deleted_at_utc` for a reader to filter on, so a soft
        // delete would leave the removed lesson visible in the outline and still
        // counted in derived progress.
        expect(first, isEmpty);
        expect(await items(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then a hard delete for an item this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(id: 'never-seen', serverSeq: 4, delete: true),
        ]);

        expect(await items(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then an unknown item type falls back to other',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(
              overrides: <String, Object?>{'item_type': 'quiz'},
            ),
          ),
        ]);

        // The CHECK admits seven kinds and `other` is the catch-all. An unrepaired
        // eighth would be dropped by OR IGNORE and the lesson would go missing.
        expect((await items()).single['item_type'], 'other');
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a negative duration is floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(
              overrides: <String, Object?>{'duration_sec': -120},
            ),
          ),
        ]);

        // `duration_sec >= 0` is a CHECK, and a negative length would subtract
        // from the resource's total estimated time.
        expect((await items()).single['duration_sec'], 0);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then a payload claiming an item is its own parent is corrected',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(
              overrides: <String, Object?>{'parent_id': 'item-1'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await items()).single;
        // `parent_id <> id` is a CHECK. Beyond that, a self-parented item is a
        // cycle the outline renderer would recurse on forever.
        expect(row['parent_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('022'),
      'then an item with no course is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            id: 'orphan',
            payload: <String, Object?>{'id': 'orphan', 'title': 'No course'},
          ),
          itemChange(id: 'healthy', serverSeq: 12),
        ]);

        expect(
          (await items()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // study_session
  // -------------------------------------------------------------------------

  Map<String, Object?> sessionPayload({
    String logicalId = 'logical-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'course_id': _seedCourseId,
    'logical_id': logicalId,
    'item_id': null,
    'focus_session_id': 'focus-abc',
    'started_at_utc': 1700000000,
    'ended_at_utc': 1700003600,
    'duration_sec': 3600,
    'note': 'read on the train',
    'version': 2,
    'supersedes_id': null,
    'is_current': true,
    ...?overrides,
  };

  RemoteChange sessionChange({
    String id = 'sess-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'study_session',
    id: id,
    payload: payload ?? sessionPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled study_session lands on the device', () {
    testWithEvidence(
      _evidence('023'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[sessionChange(serverSeq: 25)]);

        final Map<String, Object?> row = (await sessions()).single;
        expect(row['course_id'], _seedCourseId);
        expect(row['logical_id'], 'logical-1');
        expect(row['focus_session_id'], 'focus-abc');
        expect(row['started_at_utc'], 1700000000);
        expect(row['ended_at_utc'], 1700003600);
        expect(row['duration_sec'], 3600);
        expect(row['note'], 'read on the train');
        expect(row['version'], 2);
        expect(row['is_current'], 1);
        expect(row['created_at_utc'], 25);
      },
    );

    testWithEvidence(
      _evidence('024'),
      'then the measured instants are the payload ones, not the server sequence',
      () async {
        await applyPage(<RemoteChange>[sessionChange(serverSeq: 88)]);

        final Map<String, Object?> row = (await sessions()).single;
        // A session is a measurement of time the user actually spent. Restamping
        // it with the delivery sequence would move the study time into a different
        // day and change every total built on it.
        expect(row['started_at_utc'], 1700000000);
        expect(row['ended_at_utc'], 1700003600);
      },
    );

    testWithEvidence(
      _evidence('025'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange session = sessionChange();

        await applyPage(<RemoteChange>[session]);
        final List<Map<String, Object?>> first = await sessions();
        await applyPage(<RemoteChange>[session]);

        expect(await sessions(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('026'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[sessionChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          sessionChange(
            serverSeq: 70,
            payload: sessionPayload(
              overrides: <String, Object?>{'duration_sec': 60, 'version': 3},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await sessions()).single;
        // Corrections are append-only: a new version supersedes the old one and the
        // old row's `is_current` flips. Rewriting the old row in place would erase
        // the fact that the user corrected a logged session.
        expect(row['duration_sec'], 3600);
        expect(row['version'], 2);
      },
    );

    testWithEvidence(
      _evidence('027'),
      'then a correction version records the version it supersedes',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(id: 'sess-v1', serverSeq: 1),
          sessionChange(
            id: 'sess-v2',
            serverSeq: 2,
            payload: sessionPayload(
              logicalId: 'logical-2',
              overrides: <String, Object?>{
                'version': 3,
                'supersedes_id': 'sess-v1',
                'duration_sec': 1800,
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await sessions();
        expect(written, hasLength(2));
        // The chain is how a total knows to count the corrected duration once
        // rather than both versions.
        expect(
          written.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'sess-v2',
          )['supersedes_id'],
          'sess-v1',
        );
      },
    );

    testWithEvidence(
      _evidence('028'),
      'then a delete does not remove the logged session',
      () async {
        await applyPage(<RemoteChange>[sessionChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          sessionChange(serverSeq: 5, delete: true),
        ]);

        // There is no `deleted_at_utc` column, and undoing a logged session is an
        // `undone` event plus a superseding version rather than a physical delete.
        expect(await sessions(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('029'),
      'then an end before the start collapses onto the start',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(
            payload: sessionPayload(
              overrides: <String, Object?>{'ended_at_utc': 1600000000},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await sessions()).single;
        // `ended_at_utc >= started_at_utc` is a CHECK, and OR IGNORE would drop the
        // whole session — the study time would vanish rather than look wrong.
        expect(row['started_at_utc'], 1700000000);
        expect(row['ended_at_utc'], 1700000000);
      },
    );

    testWithEvidence(
      _evidence('030'),
      'then a missing end falls back to the start',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(
            payload: sessionPayload(
              overrides: <String, Object?>{'ended_at_utc': null},
            ),
          ),
        ]);

        // The column is NOT NULL; a zero-length session is recoverable by a
        // correction, a missing row is not.
        expect((await sessions()).single['ended_at_utc'], 1700000000);
      },
    );

    testWithEvidence(
      _evidence('031'),
      'then a negative duration is floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(
            payload: sessionPayload(
              overrides: <String, Object?>{'duration_sec': -900},
            ),
          ),
        ]);

        // `duration_sec >= 0` is a CHECK, and a negative duration would subtract
        // from the resource's study total.
        expect((await sessions()).single['duration_sec'], 0);
      },
    );

    testWithEvidence(
      _evidence('032'),
      'then a non-positive version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(
            payload: sessionPayload(overrides: <String, Object?>{'version': 0}),
          ),
        ]);

        expect((await sessions()).single['version'], 1);
      },
    );

    testWithEvidence(
      _evidence('033'),
      'then a session with no course or no logical id is skipped and the '
      'healthy change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          sessionChange(
            id: 'no-course',
            payload: <String, Object?>{'logical_id': 'logical-x'},
          ),
          sessionChange(
            id: 'no-logical',
            payload: <String, Object?>{'course_id': _seedCourseId},
          ),
          sessionChange(id: 'healthy', serverSeq: 13),
        ]);

        expect(
          (await sessions()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // study_session_event
  // -------------------------------------------------------------------------

  Map<String, Object?> eventPayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'session_id': _seedSessionId,
        'logical_id': 'logical-seed',
        'event_kind': 'corrected',
        'payload': '{"duration_sec":1800}',
        'payload_version': 2,
        'occurred_at_utc': 1700000400,
        'supersedes_id': null,
        ...?overrides,
      };

  RemoteChange eventChange({
    String id = 'evt-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'study_session_event',
    id: id,
    payload: payload ?? eventPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled study_session_event lands on the device', () {
    testWithEvidence(
      _evidence('034'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[eventChange()]);

        final Map<String, Object?> row = (await events()).single;
        expect(row['session_id'], _seedSessionId);
        expect(row['logical_id'], 'logical-seed');
        expect(row['event_kind'], 'corrected');
        expect(row['payload'], '{"duration_sec":1800}');
        expect(row['payload_version'], 2);
        expect(row['occurred_at_utc'], 1700000400);
        // `command_id` keys the local durable-command receipt and is meaningless
        // on another device, so replication must leave it null.
        expect(row['command_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('035'),
      'then the event instant is the payload one, not the server sequence',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 95)]);

        // The lifecycle log is ordered by this instant; restamping it would give
        // the two devices different histories for the same session.
        expect((await events()).single['occurred_at_utc'], 1700000400);
      },
    );

    testWithEvidence(
      _evidence('036'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange event = eventChange();

        await applyPage(<RemoteChange>[event]);
        final List<Map<String, Object?>> first = await events();
        await applyPage(<RemoteChange>[event]);

        expect(await events(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('037'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          eventChange(
            serverSeq: 60,
            payload: eventPayload(
              overrides: <String, Object?>{
                'event_kind': 'undone',
                'occurred_at_utc': 1800000000,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await events()).single;
        // The event log is the audit trail the session history is rebuilt from. An
        // undo is a new event, not a rewrite of the event it undoes.
        expect(row['event_kind'], 'corrected');
        expect(row['occurred_at_utc'], 1700000400);
      },
    );

    testWithEvidence(
      _evidence('038'),
      'then a delete does not remove the immutable event',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          eventChange(serverSeq: 5, delete: true),
        ]);

        expect(await events(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('039'),
      'then an unknown event kind falls back to logged',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            payload: eventPayload(
              overrides: <String, Object?>{'event_kind': 'paused'},
            ),
          ),
        ]);

        // The CHECK admits three kinds. An unrepaired fourth is dropped by OR
        // IGNORE, leaving a session whose history has a hole in it.
        expect((await events()).single['event_kind'], 'logged');
      },
    );

    testWithEvidence(
      _evidence('040'),
      'then a non-positive payload version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            payload: eventPayload(
              overrides: <String, Object?>{'payload_version': 0},
            ),
          ),
        ]);

        // The payload version tells a future build how to read the JSON blob; zero
        // identifies no schema at all.
        expect((await events()).single['payload_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('041'),
      'then an event with no session or no logical id is skipped and the '
      'healthy change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            id: 'no-session',
            payload: <String, Object?>{'logical_id': 'logical-seed'},
          ),
          eventChange(
            id: 'no-logical',
            payload: <String, Object?>{'session_id': _seedSessionId},
          ),
          eventChange(id: 'healthy', serverSeq: 14),
        ]);

        expect(
          (await events()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });
}
