/// Batch 3 — the recurrence remote appliers: `recurrence_rule`,
/// `task_occurrence`, and `task_occurrence_event` (R-SYNC-002, R-SYNC-003,
/// R-TASK-005, R-TASK-006, R-TASK-007).
///
/// All three tables are append-only: a schedule version and an occurrence event
/// are immutable once written, and the occurrence projection is written once by
/// replication. The writers therefore use `INSERT OR IGNORE`, which is the
/// detail that makes these tests worth having: `OR IGNORE` swallows NOT NULL and
/// CHECK violations *silently*. A payload the codec fails to repair does not
/// raise — the row simply never appears, and the receiving device ends up with a
/// recurring task that never repeats and no error anywhere. Every assertion below
/// that a row exists with a repaired value is therefore also an assertion that
/// the codec, not SQLite, decided the value.
///
/// The constraints being pinned:
///
///  * `recurrence_rules` — `frequency` enum, `interval >= 1`, `version >= 1`,
///    `strategy_version >= 1`, `count_limit >= 1`, `count_limit` XOR
///    `until_date`, `time_of_day_seconds` in 0..86399, and a NOT NULL
///    `series_id`.
///  * `task_occurrences` — `status` enum and `generated_version >= 1`.
///  * `task_occurrence_events` — `event_kind` enum.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-TASK-005, R-TASK-006,
/// R-TASK-007**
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
const String _taskId = 'task-1';
const String _seedRuleId = 'rule-seed';
const String _seedOccurrenceId = 'occ-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-RECURRENCE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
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
    // The recurrence tables are inherited-area children of a task; every one of
    // them carries a composite FK to `tasks (profile_id, id)`, which a foreign
    // key error would raise on rather than ignore.
    await db.customStatement(
      'INSERT INTO tasks '
      '(id, profile_id, life_area_id, title, status, priority, rank, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 'Water the plants', 'open', 'none', 'a0', 0, 0)",
      <Object?>[_taskId, _profileId, _areaId],
    );
    // A schedule version for occurrences to point at, and an occurrence for
    // events to hang off. Seeded directly so each group's tests are independent
    // of another applier having run first.
    await db.customStatement(
      'INSERT INTO recurrence_rules '
      '(id, profile_id, task_id, series_id, version, '
      'effective_occurrence_key, frequency, "interval", start_date, '
      'timezone_id, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, 1, '2026-08-01', 'daily', 1, '2026-08-01', "
      "'Etc/UTC', 0, 0)",
      <Object?>[_seedRuleId, _profileId, _taskId, _seedRuleId],
    );
    await db.customStatement(
      'INSERT INTO task_occurrences '
      '(id, profile_id, task_id, schedule_version_id, '
      'original_schedule_version_id, occurrence_key, status, '
      'created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, ?, '2026-08-01', 'open', 0, 0)",
      <Object?>[
        _seedOccurrenceId,
        _profileId,
        _taskId,
        _seedRuleId,
        _seedRuleId,
      ],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: taskRepositoryFactories,
    );
    registry = RemoteApplierRegistry(taskRemoteAppliers(ProfileId(_profileId)));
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

  Future<List<Map<String, Object?>>> rows(String sql) async {
    final List<QueryRow> result = await db
        .customSelect(
          sql,
          variables: <Variable<Object>>[Variable<String>(_profileId)],
        )
        .get();
    return result.map((QueryRow r) => r.data).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> rules() => rows(
    'SELECT id, task_id, series_id, version, predecessor_id, '
    'effective_occurrence_key, closed_at_occurrence_key, frequency, '
    '"interval", by_weekdays, by_month_days, count_limit, until_date, '
    'timezone_id, start_date, time_of_day_seconds, strategy_version, '
    'created_at_utc, updated_at_utc FROM recurrence_rules '
    'WHERE profile_id = ? AND id <> \'$_seedRuleId\' ORDER BY id',
  );

  Future<List<Map<String, Object?>>> occurrences() => rows(
    'SELECT id, task_id, schedule_version_id, original_schedule_version_id, '
    'occurrence_key, status, generated_version, occurrence_due_at_utc, '
    'occurrence_timezone, created_at_utc, updated_at_utc '
    'FROM task_occurrences '
    'WHERE profile_id = ? AND id <> \'$_seedOccurrenceId\' ORDER BY id',
  );

  Future<List<Map<String, Object?>>> events() => rows(
    'SELECT id, occurrence_id, command_id, event_kind, payload, '
    'payload_version, occurred_at_utc, supersedes_id '
    'FROM task_occurrence_events WHERE profile_id = ? ORDER BY id',
  );

  // -------------------------------------------------------------------------
  // recurrence_rule
  // -------------------------------------------------------------------------

  Map<String, Object?> rulePayload({
    String id = 'rule-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'task_id': _taskId,
    'series_id': 'series-1',
    'version': 2,
    'predecessor_id': 'rule-0',
    'effective_occurrence_key': '2026-08-04',
    'closed_at_occurrence_key': null,
    'frequency': 'weekly',
    'interval': 2,
    'start_date': '2026-08-03',
    'timezone_id': 'Asia/Kolkata',
    'by_weekdays': 'mo,we',
    'by_month_days': null,
    'time_of_day_seconds': 32400,
    'count_limit': 12,
    'until_date': null,
    'strategy_version': 3,
    ...?overrides,
  };

  RemoteChange ruleChange({
    String id = 'rule-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'recurrence_rule',
    id: id,
    payload: payload ?? rulePayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled recurrence_rule lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[ruleChange(serverSeq: 7)]);

        final Map<String, Object?> row = (await rules()).single;
        expect(row['task_id'], _taskId);
        expect(row['series_id'], 'series-1');
        expect(row['version'], 2);
        expect(row['predecessor_id'], 'rule-0');
        expect(row['effective_occurrence_key'], '2026-08-04');
        expect(row['frequency'], 'weekly');
        expect(row['interval'], 2);
        expect(row['start_date'], '2026-08-03');
        expect(row['timezone_id'], 'Asia/Kolkata');
        expect(row['by_weekdays'], 'mo,we');
        expect(row['time_of_day_seconds'], 32400);
        expect(row['count_limit'], 12);
        expect(row['strategy_version'], 3);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[ruleChange(serverSeq: 41)]);

        final Map<String, Object?> row = (await rules()).single;
        // Two devices applying the same feed must end up byte-identical, so a
        // rebuilt manifest or a checksum comparison cannot see a difference that
        // is really just "these rows were written at different wall-clock times".
        expect(row['created_at_utc'], 41);
        expect(row['updated_at_utc'], 41);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange rule = ruleChange();

        await applyPage(<RemoteChange>[rule]);
        final List<Map<String, Object?>> first = await rules();
        await applyPage(<RemoteChange>[rule]);

        // A pull page can be redelivered after a dropped acknowledgement; a
        // replay that shifted any value would make the two devices disagree.
        expect(await rules(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[ruleChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          ruleChange(
            serverSeq: 99,
            payload: rulePayload(
              overrides: <String, Object?>{
                'frequency': 'monthly',
                'interval': 9,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await rules()).single;
        // A schedule version is immutable: editing a repeat closes the version
        // and appends a successor. If a second change could rewrite it, the
        // occurrence history generated from the original pattern would no longer
        // be explainable by the row that supposedly produced it.
        expect(row['frequency'], 'weekly');
        expect(row['interval'], 2);
        expect(row['created_at_utc'], 1);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then a delete does not remove the immutable version',
      () async {
        await applyPage(<RemoteChange>[ruleChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[ruleChange(serverSeq: 5, delete: true)]);

        // `recurrence_rules` has no `deleted_at_utc`. Honouring a tombstone by
        // physically deleting would orphan every occurrence that points at this
        // version through its composite foreign key.
        expect(await rules(), hasLength(1));
      },
    );
  });

  group('recurrence_rule table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('006'),
      'then a payload with no series id still lands',
      () async {
        // `series_id` is NOT NULL and the producer omits it for a first version.
        // Under INSERT OR IGNORE a null does not raise — the rule would simply
        // vanish, and the receiving device would show a recurring task that never
        // repeats with nothing in any log to explain it.
        await applyPage(<RemoteChange>[
          ruleChange(
            payload: rulePayload(
              overrides: <String, Object?>{'series_id': null},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await rules()).single;
        expect(row['series_id'], 'rule-1');
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then an unknown frequency falls back to daily',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            payload: rulePayload(
              overrides: <String, Object?>{'frequency': 'fortnightly'},
            ),
          ),
        ]);

        // A newer build could add a frequency this one does not know. Passing it
        // through hits the CHECK, and OR IGNORE would drop the rule outright.
        expect((await rules()).single['frequency'], 'daily');
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a non-positive interval, version and strategy version are lifted '
      'to one',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            payload: rulePayload(
              overrides: <String, Object?>{
                'interval': 0,
                'version': 0,
                'strategy_version': -4,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await rules()).single;
        // All three have a `>= 1` CHECK. One is the smallest value that means
        // "every period", so it is the only safe repair — zero would mean the
        // pattern generates nothing.
        expect(row['interval'], 1);
        expect(row['version'], 1);
        expect(row['strategy_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a count limit below one is dropped rather than stored',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            payload: rulePayload(
              overrides: <String, Object?>{'count_limit': 0},
            ),
          ),
        ]);

        // `count_limit IS NULL OR count_limit >= 1`. Null means unbounded, which
        // is the honest reading of "a bound that admits no occurrence".
        expect((await rules()).single['count_limit'], isNull);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'then a payload bounded by both a count and an end date drops both bounds',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            payload: rulePayload(
              overrides: <String, Object?>{
                'count_limit': 5,
                'until_date': '2026-12-31',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await rules()).single;
        // The CHECK forbids both. Keeping either one would silently invent an end
        // the user never chose, so the series becomes unbounded and stays visible
        // instead of disappearing.
        expect(row['count_limit'], isNull);
        expect(row['until_date'], isNull);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then a time of day outside the day is clamped into it',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            id: 'rule-high',
            payload: rulePayload(
              id: 'rule-high',
              overrides: <String, Object?>{'time_of_day_seconds': 90000},
            ),
          ),
          ruleChange(
            id: 'rule-low',
            serverSeq: 11,
            payload: rulePayload(
              id: 'rule-low',
              overrides: <String, Object?>{
                'series_id': 'series-2',
                'time_of_day_seconds': -1,
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await rules();
        expect(
          written.map((Map<String, Object?> r) => r['time_of_day_seconds']),
          unorderedEquals(<Object?>[86399, 0]),
        );
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a rule with no task or no effective key is skipped and the rest of '
      'the page still applies',
      () async {
        await applyPage(<RemoteChange>[
          ruleChange(
            id: 'no-task',
            payload: <String, Object?>{
              'id': 'no-task',
              'effective_occurrence_key': '2026-08-04',
            },
          ),
          ruleChange(
            id: 'no-key',
            payload: <String, Object?>{'id': 'no-key', 'task_id': _taskId},
          ),
          ruleChange(id: 'healthy', serverSeq: 12),
        ]);

        // One unusable change must not take the page down with it: everything
        // else on that page would then be stuck until the server stops sending
        // the bad row.
        expect(
          (await rules()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // task_occurrence
  // -------------------------------------------------------------------------

  Map<String, Object?> occurrencePayload({
    String id = 'occ-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'task_id': _taskId,
    'schedule_version_id': _seedRuleId,
    'original_schedule_version_id': _seedRuleId,
    'occurrence_key': '2026-08-05',
    'status': 'completed',
    'generated_version': 3,
    'occurrence_due_at_utc': 1700000000,
    'occurrence_timezone': 'Asia/Kolkata',
    ...?overrides,
  };

  RemoteChange occurrenceChange({
    String id = 'occ-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'task_occurrence',
    id: id,
    payload: payload ?? occurrencePayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled task_occurrence lands on the device', () {
    testWithEvidence(
      _evidence('013'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 8)]);

        final Map<String, Object?> row = (await occurrences()).single;
        expect(row['task_id'], _taskId);
        expect(row['schedule_version_id'], _seedRuleId);
        expect(row['original_schedule_version_id'], _seedRuleId);
        expect(row['occurrence_key'], '2026-08-05');
        expect(row['status'], 'completed');
        expect(row['generated_version'], 3);
        expect(row['occurrence_due_at_utc'], 1700000000);
        expect(row['occurrence_timezone'], 'Asia/Kolkata');
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then both timestamps come from the server sequence',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 23)]);

        final Map<String, Object?> row = (await occurrences()).single;
        expect(row['created_at_utc'], 23);
        expect(row['updated_at_utc'], 23);
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange occurrence = occurrenceChange();

        await applyPage(<RemoteChange>[occurrence]);
        final List<Map<String, Object?>> first = await occurrences();
        await applyPage(<RemoteChange>[occurrence]);

        expect(await occurrences(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('016'),
      'then a later change with the same id converges the status projection',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          occurrenceChange(
            serverSeq: 50,
            payload: occurrencePayload(
              overrides: <String, Object?>{'status': 'cancelled'},
            ),
          ),
        ]);

        // `task_occurrences` is the MUTABLE status projection, not history —
        // completing, skipping, or splitting rewrites `status` in place, and the
        // append-only record of what happened lives in `task_occurrence_events`.
        // So a later replicated snapshot must win (Policy A, last-writer-wins on
        // the server's total order). Ignoring it, as `INSERT OR IGNORE` did,
        // meant a completion on one device never showed as completed on the
        // other — the projection stayed permanently divergent.
        expect((await occurrences()).single['status'], 'cancelled');
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a delete does not remove the occurrence',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          occurrenceChange(serverSeq: 5, delete: true),
        ]);

        // No `deleted_at_utc` column exists, and events reference the occurrence
        // through a composite foreign key.
        expect(await occurrences(), hasLength(1));
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then an unknown status falls back to open',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{'status': 'rescheduled'},
            ),
          ),
        ]);

        // `open` is the only status that asserts nothing about what the user did.
        expect((await occurrences()).single['status'], 'open');
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then a non-positive generated version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{'generated_version': 0},
            ),
          ),
        ]);

        // `generated_version >= 1`; the column counts regenerations and a fresh
        // row carries one.
        expect((await occurrences()).single['generated_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a missing original schedule version falls back to the current one',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{
                'original_schedule_version_id': null,
              },
            ),
          ),
        ]);

        // The column is NOT NULL. Null would be swallowed by OR IGNORE and the
        // occurrence would never appear; the current version is the correct
        // answer for an occurrence that has never been re-pointed.
        expect(
          (await occurrences()).single['original_schedule_version_id'],
          _seedRuleId,
        );
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then an occurrence missing its identity is skipped and the rest of the '
      'page still applies',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            id: 'no-task',
            payload: <String, Object?>{
              'id': 'no-task',
              'schedule_version_id': _seedRuleId,
              'occurrence_key': '2026-08-06',
            },
          ),
          occurrenceChange(
            id: 'no-version',
            payload: <String, Object?>{
              'id': 'no-version',
              'task_id': _taskId,
              'occurrence_key': '2026-08-07',
            },
          ),
          occurrenceChange(
            id: 'no-key',
            payload: <String, Object?>{
              'id': 'no-key',
              'task_id': _taskId,
              'schedule_version_id': _seedRuleId,
            },
          ),
          occurrenceChange(id: 'healthy', serverSeq: 14),
        ]);

        expect(
          (await occurrences()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // task_occurrence_event
  // -------------------------------------------------------------------------

  Map<String, Object?> eventPayload({
    String id = 'evt-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'occurrence_id': _seedOccurrenceId,
    'event_kind': 'override',
    'payload': '{"due":"2026-08-09"}',
    'payload_version': 2,
    'occurred_at_utc': 1700000123,
    'supersedes_id': null,
    ...?overrides,
  };

  RemoteChange eventChange({
    String id = 'evt-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'task_occurrence_event',
    id: id,
    payload: payload ?? eventPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled task_occurrence_event lands on the device', () {
    testWithEvidence(
      _evidence('022'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[eventChange()]);

        final Map<String, Object?> row = (await events()).single;
        expect(row['id'], 'evt-1');
        expect(row['occurrence_id'], _seedOccurrenceId);
        expect(row['event_kind'], 'override');
        expect(row['payload'], '{"due":"2026-08-09"}');
        expect(row['payload_version'], 2);
        expect(row['occurred_at_utc'], 1700000123);
        // `command_id` is the local durable-command receipt key. It is
        // meaningless on another device, so replication must leave it null rather
        // than import a foreign command id.
        expect(row['command_id'], isNull);
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then the event instant is taken from the payload, never from a local '
      'clock',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 77)]);

        // When the occurrence was completed is a fact about the originating
        // device. Restamping it here would reorder the event log differently on
        // every device and make undo pick a different target.
        expect((await events()).single['occurred_at_utc'], 1700000123);
      },
    );

    testWithEvidence(
      _evidence('024'),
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
      _evidence('025'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[eventChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          eventChange(
            serverSeq: 60,
            payload: eventPayload(
              overrides: <String, Object?>{
                'event_kind': 'undo',
                'occurred_at_utc': 1800000000,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await events()).single;
        // The event log is the audit trail a completion history is rebuilt from.
        // A correction is a NEW event that supersedes an old one; rewriting the
        // old one in place would erase the fact that a correction happened.
        expect(row['event_kind'], 'override');
        expect(row['occurred_at_utc'], 1700000123);
      },
    );

    testWithEvidence(
      _evidence('026'),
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
      _evidence('027'),
      'then an unknown event kind falls back to complete',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            payload: eventPayload(
              overrides: <String, Object?>{'event_kind': 'rescheduled'},
            ),
          ),
        ]);

        // The CHECK admits six kinds. An unrepaired seventh would be dropped by
        // OR IGNORE, leaving a completion that the projection claims happened but
        // no event explains.
        expect((await events()).single['event_kind'], 'complete');
      },
    );

    testWithEvidence(
      _evidence('028'),
      'then a superseding event records the event it replaces',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(id: 'evt-first', serverSeq: 1),
          eventChange(
            id: 'evt-second',
            serverSeq: 2,
            payload: eventPayload(
              id: 'evt-second',
              overrides: <String, Object?>{
                'event_kind': 'correct',
                'supersedes_id': 'evt-first',
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await events();
        expect(written, hasLength(2));
        // Undo walks this chain. Losing the link would make the correction look
        // like an independent second completion.
        expect(
          written.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'evt-second',
          )['supersedes_id'],
          'evt-first',
        );
      },
    );

    testWithEvidence(
      _evidence('029'),
      'then an event with no occurrence is skipped and the rest of the page '
      'still applies',
      () async {
        await applyPage(<RemoteChange>[
          eventChange(
            id: 'orphan',
            payload: <String, Object?>{
              'id': 'orphan',
              'event_kind': 'complete',
            },
          ),
          eventChange(id: 'healthy', serverSeq: 15),
        ]);

        expect(
          (await events()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });
}
