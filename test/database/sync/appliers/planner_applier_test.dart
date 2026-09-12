/// Batch 3 — the planner remote appliers: `planning_period`, `planning_entry`,
/// `planning_close_event`, `planning_close_item`, and
/// `planning_close_adjustment` (R-PLAN-001..004, R-SYNC-002, R-SYNC-003,
/// R-SYNC-004).
///
/// The planner is one record model rather than several planner entities, and the
/// schema keeps that coherent with two CHECKs that null out the sections which do
/// not apply to a record's kind: a `day` record uses only the daily sections, a
/// `week`/`month` record only the aggregate ones. A payload carrying both — which
/// is what an older producer or a kind change produces — would raise on the
/// period writer and abort the whole pull page.
///
/// The factual close is the other half. A close is immutable and its four counts
/// are related, not independent: `completed <= eligible`, `missed <= eligible`, and
/// `carried <= missed` because carried is a labeled subset of missed and must never
/// be double-counted. Those three are written with `INSERT OR IGNORE`, which
/// swallows CHECK violations *silently* — an unrepaired close does not raise, the
/// row simply never arrives and the period looks like it was never closed.
///
/// Delete semantics differ per entity and that difference is load-bearing: a
/// period is soft-deleted so it stays recoverable, an entry is physically removed
/// because dropping a task from a plan means it is out of the plan, and the close
/// records ignore deletes entirely because they are historical fact.
///
/// **Validates: Requirements R-PLAN-001, R-PLAN-002, R-PLAN-003, R-SYNC-002,
/// R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';

/// A day record used as the foreign-key parent for entries, and as the period the
/// close-event tests close. `ux_planning_close_events_period` allows exactly one
/// close per period, so the seeded close below hangs off a different period.
const String _dayPeriodId = 'period-day';

/// A week record carrying the seeded close event that the close-item and
/// close-adjustment tests need as a parent.
const String _weekPeriodId = 'period-week';
const String _seedCloseId = 'close-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-PLANNER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-PLAN-003'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  Future<void> seedPeriod(String id, String kind, String key) =>
      db.customStatement(
        'INSERT INTO planning_periods '
        '(id, profile_id, life_area_id, kind, period_key, prompt_version, '
        'revision, created_at_utc, updated_at_utc) '
        'VALUES (?, ?, ?, ?, ?, 1, 1, 0, 0)',
        <Object?>[id, _profileId, _areaId, kind, key],
      );

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Work', 'work', 'a0'],
    );
    await seedPeriod(_dayPeriodId, 'day', '2026-08-04');
    await seedPeriod(_weekPeriodId, 'week', '2026-W32');
    await db.customStatement(
      'INSERT INTO planning_close_events '
      '(id, profile_id, period_id, closed_at_utc, boundary_utc, '
      'metric_policy_version, source_commit_seq, eligible_count, '
      'completed_count, missed_count, carried_count, eligible_root_hash, '
      'completed_root_hash, created_at_utc) '
      "VALUES (?, ?, ?, 100, 100, 1, 1, 5, 3, 2, 1, 'eh', 'ch', 0)",
      <Object?>[_seedCloseId, _profileId, _weekPeriodId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: plannerRepositoryFactories,
    );
    registry = RemoteApplierRegistry(
      plannerRemoteAppliers(ProfileId(_profileId)),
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

  Future<List<Map<String, Object?>>> periods() => query(
    'SELECT id, life_area_id, kind, period_key, morning_plan_md, '
    'daily_plan_md, evening_reflection_md, evening_prompts_json, '
    'plan_intention_md, reflection_md, prompt_version, revision, '
    'created_at_utc, updated_at_utc, deleted_at_utc FROM planning_periods '
    "WHERE profile_id = ? AND id NOT IN ('$_dayPeriodId', '$_weekPeriodId') "
    'ORDER BY id',
  );

  Future<List<Map<String, Object?>>> entries() => query(
    'SELECT id, period_id, entity_type, entity_id, role, '
    'carried_from_entry_id, rank, added_event_id, removed_event_id, '
    'created_at_utc, updated_at_utc FROM planning_entries '
    'WHERE profile_id = ? ORDER BY id',
  );

  Future<List<Map<String, Object?>>> closeEvents() => query(
    'SELECT id, period_id, closed_at_utc, boundary_utc, '
    'metric_policy_version, source_commit_seq, eligible_count, '
    'completed_count, missed_count, carried_count, eligible_root_hash, '
    'completed_root_hash, created_at_utc FROM planning_close_events '
    "WHERE profile_id = ? AND id <> '$_seedCloseId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> closeItems() => query(
    'SELECT close_event_id, entity_type, entity_id, is_planned, is_due, '
    'task_due_date, status, source_event_id, created_at_utc '
    'FROM planning_close_items WHERE profile_id = ? ORDER BY entity_id',
  );

  Future<List<Map<String, Object?>>> adjustments() => query(
    'SELECT id, close_event_id, kind, metric_policy_version, '
    'affected_entity_type, affected_entity_id, affected_metric, '
    'prior_classification, current_classification, delta, '
    'derived_summary_json, derived_root_hash, occurred_at_utc, '
    'created_at_utc FROM planning_close_adjustments WHERE profile_id = ? '
    'ORDER BY id',
  );

  // -------------------------------------------------------------------------
  // planning_period
  // -------------------------------------------------------------------------

  Map<String, Object?> periodPayload({
    String id = 'period-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'life_area_id': _areaId,
    'kind': 'day',
    'period_key': '2026-08-10',
    'morning_plan_md': 'Three things.',
    'daily_plan_md': 'Ship the applier tests.',
    'evening_reflection_md': 'Went well.',
    'evening_prompts_json': '{"v":1}',
    'plan_intention_md': null,
    'reflection_md': null,
    'prompt_version': 2,
    'revision': 3,
    ...?overrides,
  };

  // Same class as `note`, `task` and `course`: `planning_periods` carries a
  // composite FK onto `life_areas (profile_id, id)` that the applier wrote without
  // checking, and every other test here seeds `_areaId` in `setUp`.
  test(
    'a period whose life area has not arrived comes back deferred',
    () async {
      final List<RemoteChange> unresolved = await unitOfWork
          .transaction<List<RemoteChange>>(
            (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
              change(
                entityType: 'planning_period',
                id: 'period-orphan',
                payload: periodPayload(
                  id: 'period-orphan',
                  overrides: <String, Object?>{
                    'life_area_id': 'area-not-yet-pulled',
                  },
                ),
              ),
            ]),
            origin: WriteOrigin.remoteApply,
          );

      expect(unresolved.single.entityId, 'period-orphan');
      expect(await periods(), isEmpty);
    },
  );

  RemoteChange periodChange({
    String id = 'period-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'planning_period',
    id: id,
    payload: payload ?? periodPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled planning_period lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then a day record writes every daily section',
      () async {
        await applyPage(<RemoteChange>[periodChange(serverSeq: 18)]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['life_area_id'], _areaId);
        expect(row['kind'], 'day');
        expect(row['period_key'], '2026-08-10');
        expect(row['morning_plan_md'], 'Three things.');
        expect(row['daily_plan_md'], 'Ship the applier tests.');
        expect(row['evening_reflection_md'], 'Went well.');
        expect(row['evening_prompts_json'], '{"v":1}');
        expect(row['prompt_version'], 2);
        expect(row['revision'], 3);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[periodChange(serverSeq: 37)]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['created_at_utc'], 37);
        expect(row['updated_at_utc'], 37);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange period = periodChange();

        await applyPage(<RemoteChange>[period]);
        final List<Map<String, Object?>> first = await periods();
        await applyPage(<RemoteChange>[period]);

        expect(await periods(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[periodChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          periodChange(
            serverSeq: 6,
            payload: periodPayload(
              overrides: <String, Object?>{
                'daily_plan_md': 'Rewrote the plan.',
                'evening_reflection_md': null,
                'revision': 4,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['daily_plan_md'], 'Rewrote the plan.');
        // Clearing a reflection on one device must clear it here, or the text the
        // user deleted stays readable on the other device.
        expect(row['evening_reflection_md'], isNull);
        expect(row['updated_at_utc'], 6);
        expect(row['created_at_utc'], 2);
      },
    );
  });

  group('planning_period table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('005'),
      'then a week record drops the daily sections',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            payload: periodPayload(
              overrides: <String, Object?>{
                'kind': 'week',
                'period_key': '2026-W40',
                'plan_intention_md': 'Finish the applier batch.',
                'reflection_md': 'Two entities left.',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['kind'], 'week');
        // A week record has no morning or evening. Keeping the daily text would
        // raise on the CHECK — aborting the page — and, if it somehow landed, would
        // surface a day's reflection inside a weekly review.
        expect(row['morning_plan_md'], isNull);
        expect(row['daily_plan_md'], isNull);
        expect(row['evening_reflection_md'], isNull);
        expect(row['evening_prompts_json'], isNull);
        expect(row['plan_intention_md'], 'Finish the applier batch.');
        expect(row['reflection_md'], 'Two entities left.');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then a month record keeps only the aggregate sections',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            payload: periodPayload(
              overrides: <String, Object?>{
                'kind': 'month',
                'period_key': '2026-09',
                'plan_intention_md': 'Ship sync.',
                'reflection_md': 'Shipped.',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['kind'], 'month');
        expect(row['daily_plan_md'], isNull);
        expect(row['plan_intention_md'], 'Ship sync.');
        expect(row['reflection_md'], 'Shipped.');
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a day record drops the aggregate sections',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            payload: periodPayload(
              overrides: <String, Object?>{
                'plan_intention_md': 'Belongs to a week.',
                'reflection_md': 'Also a week.',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await periods()).single;
        expect(row['kind'], 'day');
        // The second CHECK is the mirror of the first. A day carrying weekly text
        // would abort the page.
        expect(row['plan_intention_md'], isNull);
        expect(row['reflection_md'], isNull);
        expect(row['daily_plan_md'], 'Ship the applier tests.');
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then an unknown kind falls back to day and is nulled accordingly',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            payload: periodPayload(
              overrides: <String, Object?>{
                'kind': 'quarter',
                'plan_intention_md': 'Quarterly plan.',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await periods()).single;
        // `kind` admits three values. A newer build's fourth would raise, and the
        // fallback has to carry the section nulling with it or the repaired kind
        // would violate the other CHECK instead.
        expect(row['kind'], 'day');
        expect(row['plan_intention_md'], isNull);
        expect(row['daily_plan_md'], 'Ship the applier tests.');
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a non-positive prompt version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            payload: periodPayload(
              overrides: <String, Object?>{'prompt_version': 0},
            ),
          ),
        ]);

        // `prompt_version >= 1` is a CHECK; it identifies which evening prompt set
        // produced the reflection, and zero identifies none.
        expect((await periods()).single['prompt_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a period with no area or no key is skipped and the healthy change on '
      'the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          periodChange(
            id: 'no-area',
            payload: <String, Object?>{
              'id': 'no-area',
              'period_key': '2026-08-11',
            },
          ),
          periodChange(
            id: 'no-key',
            payload: <String, Object?>{'id': 'no-key', 'life_area_id': _areaId},
          ),
          periodChange(id: 'healthy', serverSeq: 11),
        ]);

        // The record is identified by (profile, area, kind, period_key); without an
        // area or a key there is no record to write.
        expect(
          (await periods()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[periodChange(serverSeq: 1)]);
        final RemoteChange death = periodChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await periods();
        await applyPage(<RemoteChange>[death]);
        expect(await periods(), equals(buried));

        await applyPage(<RemoteChange>[periodChange(serverSeq: 12)]);

        // Entries and the factual close reference the period through composite
        // foreign keys, and the written plan is user prose worth recovering.
        expect(buried.single['deleted_at_utc'], 5);
        expect(buried.single['daily_plan_md'], 'Ship the applier tests.');
        expect((await periods()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // planning_entry
  // -------------------------------------------------------------------------

  Map<String, Object?> entryPayload({
    String id = 'entry-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'period_id': _dayPeriodId,
    'entity_type': 'task',
    'entity_id': 'task-77',
    'role': 'planned',
    'carried_from_entry_id': null,
    'rank': 'a2',
    ...?overrides,
  };

  RemoteChange entryChange({
    String id = 'entry-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'planning_entry',
    id: id,
    payload: payload ?? entryPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled planning_entry lands on the device', () {
    testWithEvidence(
      _evidence('012'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[entryChange(serverSeq: 21)]);

        final Map<String, Object?> row = (await entries()).single;
        expect(row['period_id'], _dayPeriodId);
        expect(row['entity_type'], 'task');
        expect(row['entity_id'], 'task-77');
        expect(row['role'], 'planned');
        expect(row['carried_from_entry_id'], isNull);
        expect(row['rank'], 'a2');
        expect(row['created_at_utc'], 21);
        expect(row['updated_at_utc'], 21);
        // The add/remove event ids are local journal references, meaningless on
        // another device, so replication must leave them null.
        expect(row['added_event_id'], isNull);
        expect(row['removed_event_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange entry = entryChange();

        await applyPage(<RemoteChange>[entry]);
        final List<Map<String, Object?>> first = await entries();
        await applyPage(<RemoteChange>[entry]);

        expect(await entries(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then a later change wins on the rank that orders the plan',
      () async {
        await applyPage(<RemoteChange>[entryChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          entryChange(
            serverSeq: 5,
            payload: entryPayload(overrides: <String, Object?>{'rank': 'z9'}),
          ),
        ]);

        final Map<String, Object?> row = (await entries()).single;
        // Reordering a plan is expressed purely as a new fractional rank; if it did
        // not replicate the two devices would show the day in different orders.
        expect(row['rank'], 'z9');
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then a tombstone hard-deletes the entry and is idempotent',
      () async {
        await applyPage(<RemoteChange>[entryChange(serverSeq: 1)]);
        final RemoteChange death = entryChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> first = await entries();
        await applyPage(<RemoteChange>[death]);

        // An entry is a reference, not content — the task it points at is untouched.
        // There is no `deleted_at_utc` for a reader to filter on, so soft-deleting
        // would leave the removed task showing in the plan forever.
        expect(first, isEmpty);
        expect(await entries(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then a hard delete for an entry this device never saw is a no-op',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(id: 'never-seen', serverSeq: 3, delete: true),
        ]);

        expect(await entries(), isEmpty);
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a carry entry keeps the entry it was carried from',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(id: 'entry-source', serverSeq: 1),
          entryChange(
            id: 'entry-carry',
            serverSeq: 2,
            payload: entryPayload(
              id: 'entry-carry',
              overrides: <String, Object?>{
                'role': 'carry',
                'carried_from_entry_id': 'entry-source',
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await entries();
        expect(written, hasLength(2));
        final Map<String, Object?> carry = written.firstWhere(
          (Map<String, Object?> r) => r['id'] == 'entry-carry',
        );
        // Carried is a labeled subset of missed. Losing the link would make the
        // carried task look like something the user planned fresh, and the close
        // counts would stop adding up.
        expect(carry['role'], 'carry');
        expect(carry['carried_from_entry_id'], 'entry-source');
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then an unknown entity type and role fall back instead of aborting',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(
            payload: entryPayload(
              overrides: <String, Object?>{
                'entity_type': 'workout',
                'role': 'suggested',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await entries()).single;
        // A plan may only reference the four recognized types, and the role CHECK
        // admits two values; the raw pair would raise and abort the page.
        expect(row['entity_type'], 'task');
        expect(row['role'], 'planned');
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then a carry entry with no source is demoted to planned',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(
            payload: entryPayload(
              overrides: <String, Object?>{
                'role': 'carry',
                'carried_from_entry_id': null,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await entries()).single;
        // The paired CHECK makes carry and its source a single fact. A carry with
        // nothing to carry from cannot be reconciled against any close, so planned
        // is the only honest reading.
        expect(row['role'], 'planned');
        expect(row['carried_from_entry_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a planned entry carrying a source drops the source',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(id: 'entry-source', serverSeq: 1),
          entryChange(
            id: 'entry-planned',
            serverSeq: 2,
            payload: entryPayload(
              id: 'entry-planned',
              overrides: <String, Object?>{
                'entity_id': 'task-88',
                'carried_from_entry_id': 'entry-source',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await entries()).firstWhere(
          (Map<String, Object?> r) => r['id'] == 'entry-planned',
        );
        // A planned entry never carries a relation. Keeping it would let the same
        // task be counted both as freshly planned and as carried forward.
        expect(row['role'], 'planned');
        expect(row['carried_from_entry_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then an entry with no period or no referenced entity is skipped and the '
      'healthy change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          entryChange(
            id: 'no-period',
            payload: <String, Object?>{
              'id': 'no-period',
              'entity_id': 'task-1',
            },
          ),
          entryChange(
            id: 'no-entity',
            payload: <String, Object?>{
              'id': 'no-entity',
              'period_id': _dayPeriodId,
            },
          ),
          entryChange(id: 'healthy', serverSeq: 12),
        ]);

        expect(
          (await entries()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // planning_close_event
  // -------------------------------------------------------------------------

  Map<String, Object?> closePayload({
    String periodId = _dayPeriodId,
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'period_id': periodId,
    'closed_at_utc': 1700000000,
    'boundary_utc': 1699999999,
    'metric_policy_version': 2,
    'eligible_count': 8,
    'completed_count': 5,
    'missed_count': 3,
    'carried_count': 2,
    'eligible_root_hash': 'hash-eligible',
    'completed_root_hash': 'hash-completed',
    ...?overrides,
  };

  RemoteChange closeChange({
    String id = 'close-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'planning_close_event',
    id: id,
    payload: payload ?? closePayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled planning_close_event lands on the device', () {
    testWithEvidence(
      _evidence('022'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[closeChange(serverSeq: 23)]);

        final Map<String, Object?> row = (await closeEvents()).single;
        expect(row['period_id'], _dayPeriodId);
        expect(row['closed_at_utc'], 1700000000);
        expect(row['boundary_utc'], 1699999999);
        expect(row['metric_policy_version'], 2);
        expect(row['eligible_count'], 8);
        expect(row['completed_count'], 5);
        expect(row['missed_count'], 3);
        expect(row['carried_count'], 2);
        expect(row['eligible_root_hash'], 'hash-eligible');
        expect(row['completed_root_hash'], 'hash-completed');
        expect(row['created_at_utc'], 23);
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then the closing instants are the payload ones, not the server sequence',
      () async {
        await applyPage(<RemoteChange>[closeChange(serverSeq: 91)]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // When the period closed and where its day boundary fell are facts about
        // the originating device's timezone and clock. Restamping them would move
        // the boundary and change which tasks the close is even about.
        expect(row['closed_at_utc'], 1700000000);
        expect(row['boundary_utc'], 1699999999);
      },
    );

    testWithEvidence(
      _evidence('024'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange close = closeChange();

        await applyPage(<RemoteChange>[close]);
        final List<Map<String, Object?>> first = await closeEvents();
        await applyPage(<RemoteChange>[close]);

        expect(await closeEvents(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('025'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[closeChange(serverSeq: 1)]);
        // A different period, so the "one close per period" unique index cannot be
        // what rejects the second change — the primary key has to be.
        await seedPeriod('period-other', 'day', '2026-08-20');

        await applyPage(<RemoteChange>[
          closeChange(
            serverSeq: 70,
            payload: closePayload(
              periodId: 'period-other',
              overrides: <String, Object?>{'completed_count': 0},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // The factual close is written once and never rewritten; corrections are
        // appended as adjustments. Overwriting it would erase what the day actually
        // looked like when it closed.
        expect(row['period_id'], _dayPeriodId);
        expect(row['completed_count'], 5);
      },
    );

    testWithEvidence(
      _evidence('026'),
      'then a delete does not remove the factual close',
      () async {
        await applyPage(<RemoteChange>[closeChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          closeChange(serverSeq: 5, delete: true),
        ]);

        // There is no `deleted_at_utc`, and the close is the immutable record every
        // adjustment links back to.
        expect(await closeEvents(), hasLength(1));
      },
    );
  });

  group('the close counts are made coherent before the write', () {
    testWithEvidence(
      _evidence('027'),
      'then negative counts are floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{
                'eligible_count': -4,
                'completed_count': -1,
                'missed_count': -1,
                'carried_count': -1,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // All four carry a nonnegative CHECK, and under INSERT OR IGNORE the raw
        // values would drop the close silently — the period would look like it had
        // never been closed at all.
        expect(row['eligible_count'], 0);
        expect(row['completed_count'], 0);
        expect(row['missed_count'], 0);
        expect(row['carried_count'], 0);
      },
    );

    testWithEvidence(
      _evidence('028'),
      'then a completed count above the eligible count is capped at it',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{
                'eligible_count': 4,
                'completed_count': 9,
                'missed_count': 1,
                'carried_count': 1,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // You cannot complete more than was eligible; a ratio above 100% is what
        // the CHECK exists to prevent.
        expect(row['completed_count'], 4);
      },
    );

    testWithEvidence(
      _evidence('029'),
      'then a missed count above the eligible count is capped at it',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{
                'eligible_count': 4,
                'completed_count': 1,
                'missed_count': 11,
                'carried_count': 0,
              },
            ),
          ),
        ]);

        expect((await closeEvents()).single['missed_count'], 4);
      },
    );

    testWithEvidence(
      _evidence('030'),
      'then a carried count above the missed count is capped at it',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{
                'eligible_count': 8,
                'completed_count': 3,
                'missed_count': 2,
                'carried_count': 7,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // Carried is a labeled subset of missed, never an independent count.
        // Letting it exceed missed would double-count the same task.
        expect(row['missed_count'], 2);
        expect(row['carried_count'], 2);
      },
    );

    testWithEvidence(
      _evidence('031'),
      'then capping missed also caps carried below it',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{
                'eligible_count': 2,
                'completed_count': 1,
                'missed_count': 9,
                'carried_count': 9,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeEvents()).single;
        // The two caps have to compose: repairing missed first and then carried
        // against the repaired value is what keeps both CHECKs satisfied at once.
        expect(row['missed_count'], 2);
        expect(row['carried_count'], 2);
      },
    );

    testWithEvidence(
      _evidence('032'),
      'then a non-positive metric policy version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            payload: closePayload(
              overrides: <String, Object?>{'metric_policy_version': 0},
            ),
          ),
        ]);

        // `metric_policy_version >= 1` is a CHECK; it identifies the rules the
        // counts were computed under so a later recomputation is explainable.
        expect((await closeEvents()).single['metric_policy_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('033'),
      'then a close with no period is skipped and the healthy change on the '
      'same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          closeChange(
            id: 'orphan',
            payload: <String, Object?>{'eligible_count': 3},
          ),
          closeChange(id: 'healthy', serverSeq: 12),
        ]);

        expect(
          (await closeEvents()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // planning_close_item
  // -------------------------------------------------------------------------

  Map<String, Object?> itemPayload({
    String entityId = 'task-90',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'close_event_id': _seedCloseId,
    'entity_type': 'task',
    'entity_id': entityId,
    'is_planned': true,
    'is_due': false,
    'task_due_date': '2026-08-04',
    'status': 'completed',
    'source_event_id': 'evt-source',
    ...?overrides,
  };

  RemoteChange itemChange({
    String id = 'item-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'planning_close_item',
    id: id,
    payload: payload ?? itemPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled planning_close_item lands on the device', () {
    testWithEvidence(
      _evidence('034'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 25)]);

        final Map<String, Object?> row = (await closeItems()).single;
        expect(row['close_event_id'], _seedCloseId);
        expect(row['entity_type'], 'task');
        expect(row['entity_id'], 'task-90');
        expect(row['is_planned'], 1);
        expect(row['is_due'], 0);
        expect(row['task_due_date'], '2026-08-04');
        expect(row['status'], 'completed');
        expect(row['source_event_id'], 'evt-source');
        expect(row['created_at_utc'], 25);
      },
    );

    testWithEvidence(
      _evidence('035'),
      'then an unknown flag stays unknown rather than becoming false',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(
              overrides: <String, Object?>{'is_planned': null, 'is_due': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await closeItems()).single;
        // Both columns are nullable on purpose: "we do not know whether this was
        // planned" is a different fact from "it was not planned", and collapsing
        // the two would silently change what the close says happened.
        expect(row['is_planned'], isNull);
        expect(row['is_due'], isNull);
      },
    );

    testWithEvidence(
      _evidence('036'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange item = itemChange();

        await applyPage(<RemoteChange>[item]);
        final List<Map<String, Object?>> first = await closeItems();
        await applyPage(<RemoteChange>[item]);

        expect(await closeItems(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('037'),
      'then a later change for the same item does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          itemChange(
            serverSeq: 60,
            payload: itemPayload(
              overrides: <String, Object?>{'status': 'missed'},
            ),
          ),
        ]);

        // The item is part of the immutable close snapshot, keyed by
        // (profile, close event, entity type, entity id). A later status would
        // rewrite what the day looked like when it closed; a real correction is an
        // appended adjustment instead.
        expect((await closeItems()).single['status'], 'completed');
      },
    );

    testWithEvidence(
      _evidence('038'),
      'then a delete does not remove the captured item',
      () async {
        await applyPage(<RemoteChange>[itemChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[itemChange(serverSeq: 4, delete: true)]);

        expect(await closeItems(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('039'),
      'then an unknown entity type falls back to task',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(
              overrides: <String, Object?>{'entity_type': 'goal'},
            ),
          ),
        ]);

        // Only tasks and habit occurrences are captured in a close, and the CHECK
        // enforces it. An unrepaired third value is dropped by OR IGNORE and the
        // item disappears from the snapshot.
        expect((await closeItems()).single['entity_type'], 'task');
      },
    );

    testWithEvidence(
      _evidence('040'),
      'then a missing status stores an empty marker rather than nothing',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            payload: itemPayload(overrides: <String, Object?>{'status': null}),
          ),
        ]);

        // `status` is NOT NULL, so a null would be swallowed and the item would
        // silently drop out of the close snapshot.
        expect((await closeItems()).single['status'], '');
      },
    );

    testWithEvidence(
      _evidence('041'),
      'then an item with no close event or no entity is skipped and the healthy '
      'change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          itemChange(
            id: 'no-close',
            payload: <String, Object?>{'entity_id': 'task-1'},
          ),
          itemChange(
            id: 'no-entity',
            payload: <String, Object?>{'close_event_id': _seedCloseId},
          ),
          itemChange(
            id: 'healthy',
            serverSeq: 12,
            payload: itemPayload(entityId: 'task-healthy'),
          ),
        ]);

        expect(
          (await closeItems()).map((Map<String, Object?> r) => r['entity_id']),
          unorderedEquals(<Object?>['task-healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // planning_close_adjustment
  // -------------------------------------------------------------------------

  Map<String, Object?> adjustmentPayload({
    String id = 'adj-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'close_event_id': _seedCloseId,
    'kind': 'policy_recomputation',
    'metric_policy_version': 3,
    'affected_entity_type': 'task',
    'affected_entity_id': 'task-90',
    'affected_metric': 'completed',
    'prior_classification': 'missed',
    'current_classification': 'completed',
    'delta': 1,
    'derived_summary_json': '{"completed":6}',
    'derived_root_hash': 'hash-derived',
    ...?overrides,
  };

  RemoteChange adjustmentChange({
    String id = 'adj-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'planning_close_adjustment',
    id: id,
    payload: payload ?? adjustmentPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled planning_close_adjustment lands on the device', () {
    testWithEvidence(
      _evidence('042'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[adjustmentChange(serverSeq: 27)]);

        final Map<String, Object?> row = (await adjustments()).single;
        expect(row['close_event_id'], _seedCloseId);
        expect(row['kind'], 'policy_recomputation');
        expect(row['metric_policy_version'], 3);
        expect(row['affected_entity_type'], 'task');
        expect(row['affected_entity_id'], 'task-90');
        expect(row['affected_metric'], 'completed');
        expect(row['prior_classification'], 'missed');
        expect(row['current_classification'], 'completed');
        expect(row['delta'], 1);
        expect(row['derived_summary_json'], '{"completed":6}');
        expect(row['derived_root_hash'], 'hash-derived');
        expect(row['occurred_at_utc'], 27);
        expect(row['created_at_utc'], 27);
      },
    );

    testWithEvidence(
      _evidence('043'),
      'then a negative delta is preserved',
      () async {
        await applyPage(<RemoteChange>[
          adjustmentChange(
            payload: adjustmentPayload(
              overrides: <String, Object?>{
                'delta': -1,
                'prior_classification': 'completed',
                'current_classification': 'missed',
              },
            ),
          ),
        ]);

        // A correction can move a count down as well as up, and there is no CHECK
        // bounding it. Clamping it to zero would make the adjusted total wrong.
        expect((await adjustments()).single['delta'], -1);
      },
    );

    testWithEvidence(
      _evidence('044'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange adjustment = adjustmentChange();

        await applyPage(<RemoteChange>[adjustment]);
        final List<Map<String, Object?>> first = await adjustments();
        await applyPage(<RemoteChange>[adjustment]);

        expect(await adjustments(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('045'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[adjustmentChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          adjustmentChange(
            serverSeq: 60,
            payload: adjustmentPayload(
              // A different affected metric, so the partial unique index on the
              // affected tuple cannot be what rejects this — the primary key must be.
              overrides: <String, Object?>{
                'affected_metric': 'missed',
                'delta': 99,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await adjustments()).single;
        // Adjustments are append-only: a further correction is another row, not an
        // edit. Rewriting one would lose the intermediate state the audit trail
        // exists to preserve.
        expect(row['affected_metric'], 'completed');
        expect(row['delta'], 1);
      },
    );

    testWithEvidence(
      _evidence('046'),
      'then a delete does not remove the appended adjustment',
      () async {
        await applyPage(<RemoteChange>[adjustmentChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          adjustmentChange(serverSeq: 4, delete: true),
        ]);

        expect(await adjustments(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('047'),
      'then an unknown kind falls back to a source correction',
      () async {
        await applyPage(<RemoteChange>[
          adjustmentChange(
            payload: adjustmentPayload(
              overrides: <String, Object?>{'kind': 'manual_override'},
            ),
          ),
        ]);

        // The CHECK admits two kinds. An unrepaired third is dropped by OR IGNORE
        // and the correction silently never reaches this device.
        expect((await adjustments()).single['kind'], 'source_correction');
      },
    );

    testWithEvidence(
      _evidence('048'),
      'then a non-positive metric policy version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          adjustmentChange(
            payload: adjustmentPayload(
              overrides: <String, Object?>{'metric_policy_version': 0},
            ),
          ),
        ]);

        expect((await adjustments()).single['metric_policy_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('049'),
      'then an adjustment with no close event is skipped and the healthy change '
      'on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          adjustmentChange(
            id: 'orphan',
            payload: <String, Object?>{'id': 'orphan', 'delta': 1},
          ),
          adjustmentChange(
            id: 'healthy',
            serverSeq: 12,
            payload: adjustmentPayload(
              id: 'healthy',
              overrides: <String, Object?>{'affected_metric': 'eligible'},
            ),
          ),
        ]);

        // An adjustment only means something relative to the close it corrects.
        expect(
          (await adjustments()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });
}
