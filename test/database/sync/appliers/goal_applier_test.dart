/// Batch 3 — the goals remote appliers: `goal` and `milestone` (R-GOAL-001,
/// R-GOAL-002, R-GOAL-004, R-GOAL-006, R-GOAL-007, R-SYNC-002, R-SYNC-003,
/// R-SYNC-004).
///
/// The interesting constraint is the progress pairing. Progress is never stored
/// as authoritative: a goal is either `manual` — carrying a clamped 0..1 value —
/// or `derived`, carrying none, and the table enforces that as one CHECK over
/// both columns. A payload where the mode and the value disagree is exactly what
/// an older producer or a mid-edit sync produces, and because the writer is a
/// plain `INSERT ... ON CONFLICT DO UPDATE` an unrepaired violation raises and
/// aborts the whole pull page.
///
/// The rest:
///
///  * `goals` — `status` admits four values, `progress_mode` two, `revision >= 1`,
///    `outcome_md` is NOT NULL.
///  * `milestones` — `revision >= 1`, and a composite FK to
///    `goals (profile_id, id)` that makes a milestone unapplicable before its
///    goal.
///
/// Both are soft-deleted, so both need a tombstone that stays recoverable and an
/// upsert that resurrects after an out-of-order delete.
///
/// **Validates: Requirements R-GOAL-004, R-GOAL-006, R-GOAL-007, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_repository_factories.dart';
import 'package:forge/features/goals/infrastructure/roadmap_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _seedGoalId = 'goal-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-GOAL-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-GOAL-004'),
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
      <Object?>[_areaId, _profileId, 'Health', 'health', 'a0'],
    );
    // A milestone is an inherited-area child of a goal through a composite
    // foreign key, so the parent goal is seeded directly rather than relying on
    // the goal applier having run first.
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, status, progress_mode, rank, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Run a marathon', 'active', 'derived', 'a0', 0, 0)",
      <Object?>[_seedGoalId, _profileId, _areaId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: <Type, RepositoryFactory>{
        ...goalRepositoryFactories,
        ...roadmapRepositoryFactories,
      },
    );
    registry = RemoteApplierRegistry(goalRemoteAppliers(ProfileId(_profileId)));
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

  Future<List<Map<String, Object?>>> goals() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, life_area_id, title, outcome_md, status, target_date, '
          'progress_mode, manual_progress, note_id, archived_at_utc, rank, '
          'revision, created_at_utc, updated_at_utc, deleted_at_utc '
          "FROM goals WHERE profile_id = ? AND id <> '$_seedGoalId' "
          'ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> milestones() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, goal_id, title, target_date, completed_at_utc, rank, '
          'revision, created_at_utc, updated_at_utc, deleted_at_utc '
          'FROM milestones WHERE profile_id = ? ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  // -------------------------------------------------------------------------
  // goal
  // -------------------------------------------------------------------------

  Map<String, Object?> goalPayload({
    String id = 'goal-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'life_area_id': _areaId,
    'title': 'Ship the sync layer',
    'outcome_md': 'Two devices agree without me thinking about it.',
    'status': 'on_hold',
    'target_date': '2026-12-31',
    'progress_mode': 'manual',
    'manual_progress': 0.4,
    'note_id': null,
    'archived_at_utc': null,
    'rank': 'a3',
    'revision': 6,
    ...?overrides,
  };

  // Same defect class as `note`, `task`, `course`, `planning_period` and the four
  // fitness entities: a composite FK onto `life_areas (profile_id, id)` written
  // without checking the parent, which SQLite's OR IGNORE does not cover. Every
  // other test in this file seeds `_areaId` in `setUp`, so the unguarded path was
  // never exercised — that is why it reached production.
  test('a goal whose life area has not arrived comes back deferred', () async {
    final List<RemoteChange> unresolved = await unitOfWork
        .transaction<List<RemoteChange>>(
          (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
            change(
              entityType: 'goal',
              id: 'goal-orphan',
              payload: goalPayload(
                id: 'goal-orphan',
                overrides: <String, Object?>{
                  'life_area_id': 'area-not-yet-pulled',
                },
              ),
            ),
          ]),
          origin: WriteOrigin.remoteApply,
        );

    expect(unresolved.single.entityId, 'goal-orphan');
    expect(await goals(), isEmpty);
  });

  RemoteChange goalChange({
    String id = 'goal-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'goal',
    id: id,
    payload: payload ?? goalPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled goal lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[goalChange(serverSeq: 13)]);

        final Map<String, Object?> row = (await goals()).single;
        expect(row['life_area_id'], _areaId);
        expect(row['title'], 'Ship the sync layer');
        expect(
          row['outcome_md'],
          'Two devices agree without me thinking about it.',
        );
        expect(row['status'], 'on_hold');
        expect(row['target_date'], '2026-12-31');
        expect(row['progress_mode'], 'manual');
        expect(row['manual_progress'], 0.4);
        expect(row['archived_at_utc'], isNull);
        expect(row['rank'], 'a3');
        expect(row['revision'], 6);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[goalChange(serverSeq: 52)]);

        final Map<String, Object?> row = (await goals()).single;
        // Both devices must hold identical rows for the same feed, so any
        // divergence check compares data rather than write times.
        expect(row['created_at_utc'], 52);
        expect(row['updated_at_utc'], 52);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange goal = goalChange();

        await applyPage(<RemoteChange>[goal]);
        final List<Map<String, Object?>> first = await goals();
        await applyPage(<RemoteChange>[goal]);

        expect(await goals(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[goalChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          goalChange(
            serverSeq: 6,
            payload: goalPayload(
              overrides: <String, Object?>{
                'title': 'Ship it',
                'status': 'achieved',
                'manual_progress': 1.0,
                'archived_at_utc': 500,
                'rank': 'b1',
                'revision': 7,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await goals()).single;
        expect(row['title'], 'Ship it');
        expect(row['status'], 'achieved');
        expect(row['manual_progress'], 1.0);
        // Archival is orthogonal to status and must replicate on its own.
        expect(row['archived_at_utc'], 500);
        expect(row['revision'], 7);
        expect(row['updated_at_utc'], 6);
        expect(row['created_at_utc'], 2);
      },
    );
  });

  group('goal table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('005'),
      'then an unknown status falls back to active',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(
              overrides: <String, Object?>{'status': 'deferred'},
            ),
          ),
        ]);

        // A newer build could add a status. Passing it through raises on the CHECK
        // and takes every unrelated entity on the page down with it.
        expect((await goals()).single['status'], 'active');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then an unknown progress mode falls back to derived and drops the value',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(
              overrides: <String, Object?>{'progress_mode': 'weighted'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await goals()).single;
        // Derived is the safe fallback: progress is recomputed from roadmap topics
        // rather than asserting a number nobody entered.
        expect(row['progress_mode'], 'derived');
        expect(row['manual_progress'], isNull);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a manual goal with no value starts at zero',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(
              overrides: <String, Object?>{'manual_progress': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await goals()).single;
        // The CHECK requires a non-null value in manual mode. Zero is the only
        // value that claims no progress was made.
        expect(row['progress_mode'], 'manual');
        expect(row['manual_progress'], 0.0);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a manual value outside zero to one is clamped into range',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            id: 'goal-over',
            payload: goalPayload(
              id: 'goal-over',
              overrides: <String, Object?>{'manual_progress': 2.5},
            ),
          ),
          goalChange(
            id: 'goal-under',
            serverSeq: 11,
            payload: goalPayload(
              id: 'goal-under',
              overrides: <String, Object?>{'manual_progress': -0.75},
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await goals();
        // The CHECK bounds the value to 0..1; a raw 2.5 would abort the page.
        expect(
          written.map((Map<String, Object?> r) => r['manual_progress']),
          unorderedEquals(<Object?>[1.0, 0.0]),
        );
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a derived goal carrying a manual value drops it',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(
              overrides: <String, Object?>{
                'progress_mode': 'derived',
                'manual_progress': 0.9,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await goals()).single;
        // A stale manual number stored alongside derived mode would be read as
        // authoritative progress the roadmap does not support.
        expect(row['progress_mode'], 'derived');
        expect(row['manual_progress'], isNull);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        expect((await goals()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a goal with no outcome text stores an empty document',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            payload: goalPayload(
              overrides: <String, Object?>{'outcome_md': null},
            ),
          ),
        ]);

        // `outcome_md` is NOT NULL; a goal without a written outcome is ordinary.
        expect((await goals()).single['outcome_md'], '');
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a goal with no area is skipped and the healthy change on the same '
      'page still applies',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(
            id: 'broken',
            payload: <String, Object?>{'id': 'broken', 'title': 'No area'},
          ),
          goalChange(id: 'healthy', serverSeq: 11),
        ]);

        expect(
          (await goals()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  group('goal deletes and resurrection', () {
    testWithEvidence(
      _evidence('013'),
      'then a tombstone soft-deletes and is idempotent',
      () async {
        await applyPage(<RemoteChange>[goalChange(serverSeq: 1)]);
        final RemoteChange death = goalChange(serverSeq: 8, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await goals();
        await applyPage(<RemoteChange>[death]);

        // A deleted goal stays recoverable from trash, and its milestones keep
        // their parent row so restoring brings the whole tree back.
        expect(first.single['deleted_at_utc'], 8);
        expect(await goals(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then an edit after a delete resurrects the goal',
      () async {
        await applyPage(<RemoteChange>[goalChange(serverSeq: 1)]);
        await applyPage(<RemoteChange>[goalChange(serverSeq: 8, delete: true)]);

        await applyPage(<RemoteChange>[goalChange(serverSeq: 14)]);

        expect((await goals()).single['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then a tombstone for a goal this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          goalChange(id: 'never-seen', serverSeq: 4, delete: true),
        ]);

        expect(await goals(), isEmpty);
      },
    );
  });

  // -------------------------------------------------------------------------
  // milestone
  // -------------------------------------------------------------------------

  Map<String, Object?> milestonePayload({
    String id = 'ms-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'goal_id': _seedGoalId,
    'title': 'First 10k',
    'target_date': '2026-09-30',
    'completed_at_utc': 1700000000,
    'rank': 'a1',
    'revision': 3,
    ...?overrides,
  };

  RemoteChange milestoneChange({
    String id = 'ms-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'milestone',
    id: id,
    payload: payload ?? milestonePayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled milestone lands on the device', () {
    testWithEvidence(
      _evidence('016'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 15)]);

        final Map<String, Object?> row = (await milestones()).single;
        expect(row['goal_id'], _seedGoalId);
        expect(row['title'], 'First 10k');
        expect(row['target_date'], '2026-09-30');
        expect(row['completed_at_utc'], 1700000000);
        expect(row['rank'], 'a1');
        expect(row['revision'], 3);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then both timestamps come from the server sequence',
      () async {
        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 27)]);

        final Map<String, Object?> row = (await milestones()).single;
        expect(row['created_at_utc'], 27);
        expect(row['updated_at_utc'], 27);
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then the completion instant is the one the payload carries',
      () async {
        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 27)]);

        // When the milestone was reached is a fact about the originating device.
        // Restamping it with the server sequence would rewrite the user's history
        // to the moment the change happened to be delivered.
        expect((await milestones()).single['completed_at_utc'], 1700000000);
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange milestone = milestoneChange();

        await applyPage(<RemoteChange>[milestone]);
        final List<Map<String, Object?>> first = await milestones();
        await applyPage(<RemoteChange>[milestone]);

        expect(await milestones(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a later change wins and can reopen a completed milestone',
      () async {
        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          milestoneChange(
            serverSeq: 9,
            payload: milestonePayload(
              overrides: <String, Object?>{
                'title': 'First half marathon',
                'completed_at_utc': null,
                'rank': 'a2',
                'revision': 4,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await milestones()).single;
        expect(row['title'], 'First half marathon');
        // Undoing a completion on one device has to clear the instant here too,
        // or the milestone would stay ticked on this device forever.
        expect(row['completed_at_utc'], isNull);
        expect(row['rank'], 'a2');
        expect(row['updated_at_utc'], 9);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          milestoneChange(
            payload: milestonePayload(
              overrides: <String, Object?>{'revision': -2},
            ),
          ),
        ]);

        expect((await milestones()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('022'),
      'then a milestone with no goal is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          milestoneChange(
            id: 'orphan',
            payload: <String, Object?>{'id': 'orphan', 'title': 'No goal'},
          ),
          milestoneChange(id: 'healthy', serverSeq: 12),
        ]);

        // A milestone inherits its Life Area from its goal; without one there is
        // no area to place it in and the composite FK would raise, aborting the
        // page.
        expect(
          (await milestones()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then a tombstone soft-deletes and an edit afterwards resurrects it',
      () async {
        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 1)]);
        final RemoteChange death = milestoneChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await milestones();
        await applyPage(<RemoteChange>[death]);
        expect(await milestones(), equals(buried));

        await applyPage(<RemoteChange>[milestoneChange(serverSeq: 11)]);

        expect(buried.single['deleted_at_utc'], 5);
        // Deleting and restoring a milestone on another device arrives as a
        // tombstone then an upsert; the upsert must clear the marker.
        expect((await milestones()).single['deleted_at_utc'], isNull);
      },
    );
  });
}
