/// Batch 2 — the `task` remote applier (R-SYNC-002, R-SYNC-003, R-SYNC-004,
/// R-TASK-003, R-TASK-004).
///
/// `tasks` is the first applied entity with real table invariants, and they are
/// what make this non-trivial. The table enforces:
///
///  * `status`/`completed_at_utc` must agree;
///  * `due_date` XOR `due_at_utc`, and an instant due must carry a timezone;
///  * a task cannot be its own parent;
///  * `estimate_minutes >= 0`;
///  * composite foreign keys to the area and to the parent task.
///
/// A payload that violates any of them would be rejected by SQLite and abort the
/// entire pull page — taking every unrelated entity on that page with it. So the
/// codec makes the payload self-consistent before it reaches the table, and these
/// tests pin each repair.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-SYNC-004, R-TASK-003,
/// R-TASK-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-TASK-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-TASK-003'),
    RequirementId('R-TASK-004'),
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
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: taskRepositoryFactories,
    );
    registry = RemoteApplierRegistry(taskRemoteAppliers(ProfileId(_profileId)));
  });

  tearDown(() => db.close());

  RemoteChange taskChange({
    String id = 'task-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => RemoteChange(
    changeId: 'chg-$id-$serverSeq',
    entityType: 'task',
    entityId: id,
    kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
    serverSeq: ServerSeq(serverSeq),
    serverVersion: 1,
    tombstone: false,
    payload:
        payload ??
        <String, Object?>{
          'id': id,
          'life_area_id': _areaId,
          'parent_task_id': null,
          'title': 'Write the applier',
          'status': 'open',
          'priority': 'medium',
          'scheduled_date': '2026-08-04',
          'due_date': null,
          'due_at_utc': null,
          'due_timezone': null,
          'estimate_minutes': 30,
          'note_id': null,
          'rank': 'a0',
          'completed_at_utc': null,
          'revision': 3,
        },
  );

  Future<void> applyPage(List<RemoteChange> changes) =>
      unitOfWork.transaction<void>(
        (TransactionSession tx) => registry.applyAll(tx, changes),
        origin: WriteOrigin.remoteApply,
      );

  Future<List<Map<String, Object?>>> tasks() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, life_area_id, parent_task_id, title, status, priority, '
          'scheduled_date, due_date, due_at_utc, due_timezone, '
          'estimate_minutes, estimate_seconds, note_id, rank, completed_at_utc, revision, '
          'recurrence_rule_id, recurrence_version, created_at_utc, '
          'updated_at_utc, deleted_at_utc FROM tasks WHERE profile_id = ? '
          'ORDER BY id',
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return rows.map((QueryRow r) => r.data).toList(growable: false);
  }

  // The measured on-device failure, second in the chain after `note`:
  // `sync.bootstrap.activate.RemoteChangeApplyException.task.SqliteException`.
  // `tasks` has composite FKs onto `life_areas` and onto itself; this file's
  // header argued the server feed's causal order made guards unnecessary, but
  // `applyAll` iterates by `server_seq` and knows nothing of applier registration
  // order. Every other test here seeds `_areaId` in `setUp`, which is why the gap
  // survived to production.
  group('an unguarded parent no longer aborts the whole page', () {
    test(
      'a task whose life area has not arrived comes back deferred',
      () async {
        final List<RemoteChange> unresolved = await unitOfWork
            .transaction<List<RemoteChange>>(
              (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
                taskChange(
                  id: 'task-orphan-area',
                  payload: <String, Object?>{
                    'id': 'task-orphan-area',
                    'life_area_id': 'area-not-yet-pulled',
                    'parent_task_id': null,
                    'title': 'Orphan',
                    'status': 'open',
                    'priority': 'medium',
                    'rank': 'a0',
                    'revision': 1,
                  },
                ),
              ]),
              origin: WriteOrigin.remoteApply,
            );

        expect(unresolved.single.entityId, 'task-orphan-area');
        expect(await tasks(), isEmpty);
      },
    );

    test(
      'a subtask whose parent has not arrived comes back deferred',
      () async {
        final List<RemoteChange> unresolved = await unitOfWork
            .transaction<List<RemoteChange>>(
              (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
                taskChange(
                  id: 'task-orphan-parent',
                  payload: <String, Object?>{
                    'id': 'task-orphan-parent',
                    'life_area_id': _areaId,
                    'parent_task_id': 'task-never-pulled',
                    'title': 'Orphan subtask',
                    'status': 'open',
                    'priority': 'medium',
                    'rank': 'a0',
                    'revision': 1,
                  },
                ),
              ]),
              origin: WriteOrigin.remoteApply,
            );

        expect(unresolved.single.entityId, 'task-orphan-parent');
        expect(await tasks(), isEmpty);
      },
    );
  });

  group('a pulled task lands on the device', () {
    test('then a legacy minutes-only payload derives seconds', () async {
      await applyPage(<RemoteChange>[
        taskChange(
          payload: <String, Object?>{
            'id': 'legacy-duration',
            'life_area_id': _areaId,
            'title': 'Legacy duration',
            'status': 'open',
            'priority': 'none',
            'estimate_minutes': 15,
            'rank': 'a0',
            'revision': 1,
          },
        ),
      ]);

      final Map<String, Object?> row = (await tasks()).single;
      expect(row['estimate_minutes'], 15);
      expect(row['estimate_seconds'], 900);
    });

    testWithEvidence(
      _evidence('001'),
      'then an insert creates the row with every replicated field',
      () async {
        await applyPage(<RemoteChange>[taskChange(serverSeq: 7)]);

        final Map<String, Object?> row = (await tasks()).single;
        expect(row['title'], 'Write the applier');
        expect(row['life_area_id'], _areaId);
        expect(row['status'], 'open');
        expect(row['priority'], 'medium');
        expect(row['scheduled_date'], '2026-08-04');
        expect(row['estimate_minutes'], 30);
        expect(row['rank'], 'a0');
        expect(row['revision'], 3);
        expect(row['created_at_utc'], 7);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange change = taskChange();

        await applyPage(<RemoteChange>[change]);
        final List<Map<String, Object?>> first = await tasks();
        await applyPage(<RemoteChange>[change]);

        expect(await tasks(), equals(first));
      },
    );

    testWithEvidence(_evidence('003'), 'then a later change wins', () async {
      await applyPage(<RemoteChange>[taskChange(serverSeq: 1)]);

      await applyPage(<RemoteChange>[
        taskChange(
          serverSeq: 2,
          payload: <String, Object?>{
            'life_area_id': _areaId,
            'title': 'Renamed on the phone',
            'status': 'in_progress',
            'priority': 'high',
            'rank': 'b0',
            'revision': 4,
          },
        ),
      ]);

      final Map<String, Object?> row = (await tasks()).single;
      expect(row['title'], 'Renamed on the phone');
      expect(row['status'], 'in_progress');
      expect(row['priority'], 'high');
      expect(row['updated_at_utc'], 2);
    });
  });

  group('subtasks', () {
    testWithEvidence(
      _evidence('004'),
      'then a parent and its subtask apply in feed order',
      () async {
        // Causality guarantees this order: a subtask cannot have been created
        // before its parent on the originating device, and the feed preserves that
        // globally by server_seq.
        await applyPage(<RemoteChange>[
          taskChange(id: 'parent', serverSeq: 1),
          taskChange(
            id: 'child',
            serverSeq: 2,
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'parent_task_id': 'parent',
              'title': 'Subtask',
              'status': 'open',
              'priority': 'none',
              'rank': 'a1',
            },
          ),
        ]);

        final List<Map<String, Object?>> rows = await tasks();
        expect(rows, hasLength(2));
        expect(
          rows.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'child',
          )['parent_task_id'],
          'parent',
        );
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a payload claiming a task is its own parent is corrected',
      () async {
        // The table has a CHECK for this; letting it through would abort the page.
        await applyPage(<RemoteChange>[
          taskChange(
            id: 'task-1',
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'parent_task_id': 'task-1',
              'title': 'Self parented',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
            },
          ),
        ]);

        expect((await tasks()).single['parent_task_id'], isNull);
      },
    );
  });

  group('the table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('006'),
      'then a completed status without an instant gains one',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Done',
              'status': 'completed',
              'priority': 'none',
              'rank': 'a0',
              'completed_at_utc': null,
            },
          ),
        ]);

        final Map<String, Object?> row = (await tasks()).single;
        expect(row['status'], 'completed');
        // The status is what the user acted on, so it wins and the derived
        // bookkeeping instant is supplied.
        expect(row['completed_at_utc'], isNotNull);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then reopening clears a stale completion instant',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Reopened',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
              'completed_at_utc': 999,
            },
          ),
        ]);

        expect((await tasks()).single['completed_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a payload carrying both due forms keeps the instant',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Both dues',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
              'due_date': '2026-08-09',
              'due_at_utc': 1700000000,
              'due_timezone': 'Asia/Kolkata',
            },
          ),
        ]);

        final Map<String, Object?> row = (await tasks()).single;
        // due_date XOR due_at_utc: the instant is the more precise form.
        expect(row['due_at_utc'], 1700000000);
        expect(row['due_date'], isNull);
        expect(row['due_timezone'], 'Asia/Kolkata');
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then an instant due with no timezone gains one',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Instant',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
              'due_at_utc': 1700000000,
            },
          ),
        ]);

        // The paired CHECK requires it.
        expect((await tasks()).single['due_timezone'], isNotNull);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a date-only due drops any stray timezone',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Date only',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
              'due_date': '2026-08-09',
              'due_timezone': 'Asia/Kolkata',
            },
          ),
        ]);

        final Map<String, Object?> row = (await tasks()).single;
        expect(row['due_date'], '2026-08-09');
        expect(row['due_timezone'], isNull);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then an unknown status or priority falls back instead of aborting',
      () async {
        // A future version could add a status this build does not know. Passing it
        // through would hit the CHECK and abort every entity on the page.
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'From a newer build',
              'status': 'delegated',
              'priority': 'critical',
              'rank': 'a0',
            },
          ),
        ]);

        final Map<String, Object?> row = (await tasks()).single;
        expect(row['status'], 'open');
        expect(row['priority'], 'none');
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a negative estimate is dropped',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Bad estimate',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
              'estimate_minutes': -5,
            },
          ),
        ]);

        expect((await tasks()).single['estimate_minutes'], isNull);
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then a payload with no area is skipped, leaving the page intact',
      () async {
        await applyPage(<RemoteChange>[
          taskChange(
            id: 'broken',
            payload: <String, Object?>{'title': 'No area'},
          ),
          taskChange(id: 'healthy', serverSeq: 11),
        ]);

        final List<Map<String, Object?>> rows = await tasks();
        expect(rows, hasLength(1));
        expect(rows.single['id'], 'healthy');
      },
    );
  });

  group('recurrence state is not collateral damage', () {
    testWithEvidence(
      _evidence('014'),
      'then a task edit does not detach the task from its recurrence rule',
      () async {
        await applyPage(<RemoteChange>[taskChange(serverSeq: 1)]);
        // Stand in for the recurrence engine having linked a rule locally.
        // `tasks.recurrence_rule_id` carries no foreign key, so the columns can be
        // set directly without standing up a whole rule row.
        await db.customStatement(
          "UPDATE tasks SET recurrence_rule_id = 'rule-1', "
          'recurrence_version = 1 WHERE id = ?',
          <Object?>['task-1'],
        );

        // An ordinary title edit from the other device.
        await applyPage(<RemoteChange>[
          taskChange(
            serverSeq: 2,
            payload: <String, Object?>{
              'life_area_id': _areaId,
              'title': 'Renamed',
              'status': 'open',
              'priority': 'none',
              'rank': 'a0',
            },
          ),
        ]);

        final Map<String, Object?> row = (await tasks()).single;
        expect(row['title'], 'Renamed');
        // The task payload does not carry these columns, so copying `excluded`
        // would have written NULL and silently broken the repeat.
        expect(row['recurrence_rule_id'], 'rule-1');
        expect(row['recurrence_version'], 1);
      },
    );
  });

  group('deletes and resurrection', () {
    testWithEvidence(
      _evidence('015'),
      'then a tombstone soft-deletes and is idempotent',
      () async {
        await applyPage(<RemoteChange>[taskChange(serverSeq: 1)]);
        final RemoteChange death = taskChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await tasks();
        await applyPage(<RemoteChange>[death]);

        expect(first.single['deleted_at_utc'], 5);
        expect(await tasks(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then an edit after a delete resurrects the task',
      () async {
        await applyPage(<RemoteChange>[taskChange(serverSeq: 1)]);
        await applyPage(<RemoteChange>[taskChange(serverSeq: 5, delete: true)]);

        await applyPage(<RemoteChange>[taskChange(serverSeq: 9)]);

        expect((await tasks()).single['deleted_at_utc'], isNull);
      },
    );
  });
}
