/// Batch 3 — the habits remote appliers: `habit`, `habit_schedule`,
/// `habit_occurrence`, `habit_checkin`, and `habit_pause` (R-HABIT-001..007,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004).
///
/// A habit is a mutable, soft-deleted row plus four append-only children, and
/// the split matters: the schedule chain, the occurrence projection, the check-in
/// log and the pause spans are all written with `INSERT OR IGNORE`. `OR IGNORE`
/// swallows NOT NULL and CHECK violations without raising, so an unrepaired
/// payload does not fail loudly — the row simply never arrives, and the habit
/// generates no occurrences, shows no streak, and nothing anywhere says why.
/// Every assertion below that a repaired row exists is therefore also an
/// assertion that the codec decided the value rather than SQLite discarding it.
///
/// The constraints pinned:
///
///  * `habits` — `status` is `active` or `archived`; `revision >= 1`;
///    `current_schedule_version_id` is NOT NULL and owned by the schedule
///    applier, never by the habit upsert.
///  * `habit_schedules` — `frequency` and `schedule_kind` enums, `interval >= 1`,
///    `version >= 1`, `rule_version >= 1`, `week_start` in 1..7, an aggregate
///    period must be weekly or monthly, and a per-kind target group rule that
///    ties `target_kind`, `target_value`, `unit` and `display_unit` together.
///  * `habit_occurrences` — `status` enum and `normalized_total >= 0`.
///  * `habit_checkins` — `event_kind` enum, `version >= 1`, and neither
///    `raw_value` nor `normalized_value` may be negative.
///  * `habit_pauses` — `end_date >= start_date`.
///
/// **Validates: Requirements R-HABIT-001, R-HABIT-002, R-HABIT-003, R-HABIT-004,
/// R-SYNC-002, R-SYNC-003, R-SYNC-004**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../helpers/evidence.dart';
import '../../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _areaId = 'area-1';

/// The habit the schedule and pause tests hang off. It deliberately has no
/// seeded schedule, so `version` 1 stays free for the "version is lifted to one"
/// repair — `ux_habit_schedules_habit_version` is unique per habit and a
/// collision would be swallowed by INSERT OR IGNORE, making the repair look
/// broken when it was not.
const String _habitId = 'habit-1';

/// A second habit carrying the seeded schedule/occurrence chain that the
/// occurrence and check-in tests need as foreign-key parents.
const String _chainHabitId = 'habit-2';
const String _seedScheduleId = 'sched-seed';
const String _seedOccurrenceId = 'occ-seed';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-APPLY-HABIT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-HABIT-002'),
  ],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftUnitOfWork unitOfWork;
  late RemoteApplierRegistry registry;

  Future<void> seedHabit(String id, String title) => db.customStatement(
    'INSERT INTO habits '
    '(id, profile_id, life_area_id, title, current_schedule_version_id, '
    "status, rank, revision, created_at_utc, updated_at_utc) "
    "VALUES (?, ?, ?, ?, '', 'active', 'a0', 1, 0, 0)",
    <Object?>[id, _profileId, _areaId, title],
  );

  setUp(() async {
    db = openSchemaDatabase();
    await insertProfile(db, id: _profileId);
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>[_areaId, _profileId, 'Health', 'health', 'a0'],
    );
    await seedHabit(_habitId, 'Meditate');
    await seedHabit(_chainHabitId, 'Drink water');
    await db.customStatement(
      'INSERT INTO habit_schedules '
      '(id, profile_id, habit_id, version, effective_occurrence_key, '
      'frequency, schedule_kind, "interval", week_start, timezone_id, '
      'start_date, target_kind, rule_version, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, 1, '2026-08-01', 'daily', 'dated', 1, 1, 'Etc/UTC', "
      "'2026-08-01', 'boolean', 1, 0, 0)",
      <Object?>[_seedScheduleId, _profileId, _chainHabitId],
    );
    await db.customStatement(
      'INSERT INTO habit_occurrences '
      '(id, profile_id, habit_id, schedule_version_id, occurrence_key, '
      'anchor_date, status, created_at_utc, updated_at_utc) '
      "VALUES (?, ?, ?, ?, '2026-08-01', '2026-08-01', 'open', 0, 0)",
      <Object?>[_seedOccurrenceId, _profileId, _chainHabitId, _seedScheduleId],
    );
    unitOfWork = DriftUnitOfWork(
      db,
      activeProfileResolver: () => _profileId,
      repositoryFactories: habitRepositoryFactories,
    );
    registry = RemoteApplierRegistry(
      habitRemoteAppliers(ProfileId(_profileId)),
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

  Future<List<Map<String, Object?>>> habits() => query(
    'SELECT id, life_area_id, title, current_schedule_version_id, status, '
    'paused_at_utc, rank, revision, created_at_utc, updated_at_utc, '
    'deleted_at_utc FROM habits WHERE profile_id = ? '
    "AND id NOT IN ('$_habitId', '$_chainHabitId') ORDER BY id",
  );

  Future<List<Map<String, Object?>>> schedules() => query(
    'SELECT id, habit_id, version, predecessor_id, '
    'effective_occurrence_key, closed_at_occurrence_key, frequency, '
    'schedule_kind, "interval", weekdays, month_days, week_start, '
    'timezone_id, start_date, target_kind, target_value, unit, display_unit, '
    'rule_version, created_at_utc, updated_at_utc FROM habit_schedules '
    "WHERE profile_id = ? AND id <> '$_seedScheduleId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> occurrences() => query(
    'SELECT id, habit_id, schedule_version_id, occurrence_key, anchor_date, '
    'status, normalized_total, is_paused, closed_at_utc, source_commit_seq, '
    'created_at_utc, updated_at_utc FROM habit_occurrences '
    "WHERE profile_id = ? AND id <> '$_seedOccurrenceId' ORDER BY id",
  );

  Future<List<Map<String, Object?>>> checkins() => query(
    'SELECT id, habit_id, occurrence_id, logical_id, event_kind, raw_value, '
    'raw_unit, normalized_value, note, recorded_at_utc, version, '
    'supersedes_id, is_current, created_at_utc FROM habit_checkins '
    'WHERE profile_id = ? ORDER BY id',
  );

  Future<List<Map<String, Object?>>> pauses() => query(
    'SELECT id, habit_id, start_date, end_date, reason, created_at_utc '
    'FROM habit_pauses WHERE profile_id = ? ORDER BY id',
  );

  // -------------------------------------------------------------------------
  // habit
  // -------------------------------------------------------------------------

  Map<String, Object?> habitPayload({
    String id = 'habit-new',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'id': id,
    'life_area_id': _areaId,
    'title': 'Stretch every morning',
    'status': 'archived',
    'paused_at_utc': 1700000000,
    'rank': 'a3',
    'revision': 4,
    ...?overrides,
  };

  // Same defect class as `note`, `task`, `course`, `planning_period` and the four
  // fitness entities: a composite FK onto `life_areas (profile_id, id)` written
  // without checking the parent, which SQLite's OR IGNORE does not cover. Every
  // other test in this file seeds `_areaId` in `setUp`, so the unguarded path was
  // never exercised — that is why it reached production.
  test('a habit whose life area has not arrived comes back deferred', () async {
    final List<RemoteChange> unresolved = await unitOfWork
        .transaction<List<RemoteChange>>(
          (TransactionSession tx) => registry.applyAll(tx, <RemoteChange>[
            change(
              entityType: 'habit',
              id: 'habit-orphan',
              payload: habitPayload(
                id: 'habit-orphan',
                overrides: <String, Object?>{
                  'life_area_id': 'area-not-yet-pulled',
                },
              ),
            ),
          ]),
          origin: WriteOrigin.remoteApply,
        );

    expect(unresolved.single.entityId, 'habit-orphan');
    expect(await habits(), isEmpty);
  });

  RemoteChange habitChange({
    String id = 'habit-new',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'habit',
    id: id,
    payload: payload ?? habitPayload(id: id),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled habit lands on the device', () {
    testWithEvidence(
      _evidence('001'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[habitChange(serverSeq: 21)]);

        final Map<String, Object?> row = (await habits()).single;
        expect(row['life_area_id'], _areaId);
        expect(row['title'], 'Stretch every morning');
        expect(row['status'], 'archived');
        expect(row['paused_at_utc'], 1700000000);
        expect(row['rank'], 'a3');
        expect(row['revision'], 4);
        expect(row['deleted_at_utc'], isNull);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then both timestamps come from the server sequence, not a local clock',
      () async {
        await applyPage(<RemoteChange>[habitChange(serverSeq: 34)]);

        final Map<String, Object?> row = (await habits()).single;
        expect(row['created_at_utc'], 34);
        expect(row['updated_at_utc'], 34);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange habit = habitChange();

        await applyPage(<RemoteChange>[habit]);
        final List<Map<String, Object?>> first = await habits();
        await applyPage(<RemoteChange>[habit]);

        expect(await habits(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a later change wins and does not move created_at',
      () async {
        await applyPage(<RemoteChange>[habitChange(serverSeq: 2)]);

        await applyPage(<RemoteChange>[
          habitChange(
            serverSeq: 6,
            payload: habitPayload(
              overrides: <String, Object?>{
                'title': 'Stretch at night',
                'status': 'active',
                'paused_at_utc': null,
                'revision': 5,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await habits()).single;
        expect(row['title'], 'Stretch at night');
        expect(row['status'], 'active');
        // Unpausing on one device has to clear the instant here, or the habit
        // stays paused on this device and stops generating occurrences.
        expect(row['paused_at_utc'], isNull);
        expect(row['updated_at_utc'], 6);
        expect(row['created_at_utc'], 2);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then an incoming habit edit does not blank the current schedule pointer',
      () async {
        await applyPage(<RemoteChange>[
          change(
            entityType: 'habit_schedule',
            id: 'sched-pointer',
            serverSeq: 1,
            payload: <String, Object?>{
              'habit_id': _habitId,
              'version': 2,
              'effective_occurrence_key': '2026-08-02',
              'frequency': 'daily',
              'schedule_kind': 'dated',
              'target_kind': 'boolean',
            },
          ),
        ]);

        await applyPage(<RemoteChange>[
          habitChange(
            id: _habitId,
            serverSeq: 2,
            payload: habitPayload(
              id: _habitId,
              overrides: <String, Object?>{'title': 'Renamed'},
            ),
          ),
        ]);

        final List<Map<String, Object?>> row = await query(
          'SELECT title, current_schedule_version_id FROM habits '
          "WHERE profile_id = ? AND id = '$_habitId'",
        );
        expect(row.single['title'], 'Renamed');
        // The habit payload does not carry the pointer — the schedule applier owns
        // it. Copying `excluded` would write '' and the habit would silently stop
        // resolving a schedule, so no occurrence would ever be generated again.
        expect(row.single['current_schedule_version_id'], 'sched-pointer');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'then an unknown status falls back to active',
      () async {
        await applyPage(<RemoteChange>[
          habitChange(
            payload: habitPayload(
              overrides: <String, Object?>{'status': 'paused'},
            ),
          ),
        ]);

        // The CHECK admits two values. Pausing is `paused_at_utc`, not a status,
        // and an unrepaired third value raises on this writer and aborts the page.
        expect((await habits()).single['status'], 'active');
      },
    );

    testWithEvidence(
      _evidence('007'),
      'then a non-positive revision is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          habitChange(
            payload: habitPayload(overrides: <String, Object?>{'revision': 0}),
          ),
        ]);

        expect((await habits()).single['revision'], 1);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'then a habit with no area is skipped and the healthy change on the same '
      'page still applies',
      () async {
        await applyPage(<RemoteChange>[
          habitChange(
            id: 'broken',
            payload: <String, Object?>{'id': 'broken', 'title': 'No area'},
          ),
          habitChange(id: 'healthy', serverSeq: 11),
        ]);

        expect(
          (await habits()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('009'),
      'then a tombstone soft-deletes, is idempotent, and an edit resurrects it',
      () async {
        await applyPage(<RemoteChange>[habitChange(serverSeq: 1)]);
        final RemoteChange death = habitChange(serverSeq: 5, delete: true);

        await applyPage(<RemoteChange>[death]);
        final List<Map<String, Object?>> buried = await habits();
        await applyPage(<RemoteChange>[death]);
        expect(await habits(), equals(buried));

        await applyPage(<RemoteChange>[habitChange(serverSeq: 13)]);

        // The whole check-in history hangs off this row through composite foreign
        // keys, so the delete has to stay soft and the restore has to clear it.
        expect(buried.single['deleted_at_utc'], 5);
        expect((await habits()).single['deleted_at_utc'], isNull);
      },
    );
  });

  // -------------------------------------------------------------------------
  // habit_schedule
  // -------------------------------------------------------------------------

  Map<String, Object?> schedulePayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'habit_id': _habitId,
        'version': 3,
        'predecessor_id': 'sched-0',
        'effective_occurrence_key': '2026-08-04',
        'closed_at_occurrence_key': null,
        'frequency': 'weekly',
        'schedule_kind': 'aggregate',
        'interval': 2,
        'weekdays': 'mo,we,fr',
        'month_days': null,
        'week_start': 7,
        'timezone_id': 'Asia/Kolkata',
        'start_date': '2026-08-03',
        'target_kind': 'count',
        'target_value': 3,
        'unit': null,
        'display_unit': null,
        'rule_version': 2,
        ...?overrides,
      };

  RemoteChange scheduleChange({
    String id = 'sched-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'habit_schedule',
    id: id,
    payload: payload ?? schedulePayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled habit_schedule lands on the device', () {
    testWithEvidence(
      _evidence('010'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[scheduleChange(serverSeq: 22)]);

        final Map<String, Object?> row = (await schedules()).single;
        expect(row['habit_id'], _habitId);
        expect(row['version'], 3);
        expect(row['predecessor_id'], 'sched-0');
        expect(row['effective_occurrence_key'], '2026-08-04');
        expect(row['frequency'], 'weekly');
        expect(row['schedule_kind'], 'aggregate');
        expect(row['interval'], 2);
        expect(row['weekdays'], 'mo,we,fr');
        expect(row['week_start'], 7);
        expect(row['timezone_id'], 'Asia/Kolkata');
        expect(row['start_date'], '2026-08-03');
        expect(row['target_kind'], 'count');
        expect(row['target_value'], 3);
        expect(row['rule_version'], 2);
        expect(row['created_at_utc'], 22);
        expect(row['updated_at_utc'], 22);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'then the habit is pointed at the new open version',
      () async {
        await applyPage(<RemoteChange>[scheduleChange()]);

        final List<Map<String, Object?>> habit = await query(
          'SELECT current_schedule_version_id FROM habits '
          "WHERE profile_id = ? AND id = '$_habitId'",
        );
        // Occurrence generation resolves the habit's current version through this
        // pointer. Leaving it at the insert placeholder would give the habit a
        // schedule it never uses.
        expect(habit.single['current_schedule_version_id'], 'sched-1');
      },
    );

    testWithEvidence(
      _evidence('012'),
      'then a closed version does not become the habit current version',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            id: 'sched-closed',
            payload: schedulePayload(
              overrides: <String, Object?>{
                'closed_at_occurrence_key': '2026-09-01',
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> habit = await query(
          'SELECT current_schedule_version_id FROM habits '
          "WHERE profile_id = ? AND id = '$_habitId'",
        );
        // Editing "this and future" closes a version and appends a successor.
        // Pointing the habit at the closed one would resurrect the old pattern.
        expect(habit.single['current_schedule_version_id'], '');
      },
    );

    testWithEvidence(
      _evidence('013'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange schedule = scheduleChange();

        await applyPage(<RemoteChange>[schedule]);
        final List<Map<String, Object?>> first = await schedules();
        await applyPage(<RemoteChange>[schedule]);

        expect(await schedules(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('014'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[scheduleChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          scheduleChange(
            serverSeq: 80,
            payload: schedulePayload(
              overrides: <String, Object?>{
                'frequency': 'monthly',
                'interval': 6,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // A schedule version is immutable. If a later change could rewrite it, the
        // occurrences and streaks already generated from the original pattern would
        // no longer be explainable by the row that produced them.
        expect(row['frequency'], 'weekly');
        expect(row['interval'], 2);
        expect(row['created_at_utc'], 1);
      },
    );

    testWithEvidence(
      _evidence('015'),
      'then a delete does not remove the immutable version',
      () async {
        await applyPage(<RemoteChange>[scheduleChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          scheduleChange(serverSeq: 4, delete: true),
        ]);

        // There is no `deleted_at_utc` column, and occurrences reference the
        // version through a composite foreign key.
        expect(await schedules(), hasLength(1));
      },
    );
  });

  group('habit_schedule table invariants are satisfied before the write', () {
    testWithEvidence(
      _evidence('016'),
      'then unknown frequency and schedule kind fall back',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'frequency': 'fortnightly',
                'schedule_kind': 'rolling',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        expect(row['frequency'], 'daily');
        expect(row['schedule_kind'], 'dated');
      },
    );

    testWithEvidence(
      _evidence('017'),
      'then a daily aggregate period is demoted to a dated schedule',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'frequency': 'daily',
                'schedule_kind': 'aggregate',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // The table admits an aggregate period only for weekly or monthly. Under
        // INSERT OR IGNORE the unrepaired pair does not raise — the version simply
        // never arrives, and the habit generates no occurrences on this device with
        // nothing to explain it. Demoting keeps the daily cadence the payload asked
        // for; changing the frequency instead would move when the habit is due.
        expect(row['schedule_kind'], 'dated');
        expect(row['frequency'], 'daily');
      },
    );

    testWithEvidence(
      _evidence('018'),
      'then a non-positive interval, version and rule version are lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'interval': 0,
                'version': 0,
                'rule_version': -2,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // All three carry a `>= 1` CHECK. One means "every period", the smallest
        // value that still generates occurrences.
        expect(row['interval'], 1);
        expect(row['version'], 1);
        expect(row['rule_version'], 1);
      },
    );

    testWithEvidence(
      _evidence('019'),
      'then a week start outside one to seven is clamped into range',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            id: 'sched-high',
            payload: schedulePayload(
              overrides: <String, Object?>{'week_start': 9},
            ),
          ),
          scheduleChange(
            id: 'sched-low',
            serverSeq: 11,
            payload: schedulePayload(
              overrides: <String, Object?>{'version': 4, 'week_start': 0},
            ),
          ),
        ]);

        // `week_start BETWEEN 1 AND 7`. It decides where an aggregate week begins,
        // so a dropped schedule would silently change every weekly total.
        expect(
          (await schedules()).map((Map<String, Object?> r) => r['week_start']),
          unorderedEquals(<Object?>[7, 1]),
        );
      },
    );

    testWithEvidence(
      _evidence('020'),
      'then a boolean target drops any stray target value and units',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'boolean',
                'target_value': 5,
                'unit': 'ml',
                'display_unit': 'min',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // The group rule says boolean and abstinence carry no target at all.
        // Keeping the stray value would make a yes/no habit render as "5 of 5".
        expect(row['target_kind'], 'boolean');
        expect(row['target_value'], isNull);
        expect(row['unit'], isNull);
        expect(row['display_unit'], isNull);
      },
    );

    testWithEvidence(
      _evidence('021'),
      'then a count target with no positive value degrades to boolean',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'count',
                'target_value': 0,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // `count` requires `target_value > 0`. A target of zero is already met the
        // moment the day starts, so boolean is the only honest reading — and the
        // raw pair would be dropped outright by OR IGNORE.
        expect(row['target_kind'], 'boolean');
        expect(row['target_value'], isNull);
      },
    );

    testWithEvidence(
      _evidence('022'),
      'then a duration target keeps its display unit and no canonical unit',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'duration',
                'target_value': 1800,
                'unit': 'seconds',
                'display_unit': 'min',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // The group rule pairs duration with a display unit and forbids `unit`;
        // the stored value is already canonical seconds.
        expect(row['target_kind'], 'duration');
        expect(row['target_value'], 1800);
        expect(row['display_unit'], 'min');
        expect(row['unit'], isNull);
      },
    );

    testWithEvidence(
      _evidence('023'),
      'then a duration target with no display unit degrades to boolean',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'duration',
                'target_value': 1800,
                'display_unit': null,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // Without the display unit there is nothing to render "1800" as, and the
        // group rule rejects the pair.
        expect(row['target_kind'], 'boolean');
        expect(row['target_value'], isNull);
      },
    );

    testWithEvidence(
      _evidence('024'),
      'then a quantity target keeps its unit and no display unit',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'quantity',
                'target_value': 2000,
                'unit': 'ml',
                'display_unit': 'l',
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        expect(row['target_kind'], 'quantity');
        expect(row['target_value'], 2000);
        expect(row['unit'], 'ml');
        expect(row['display_unit'], isNull);
      },
    );

    testWithEvidence(
      _evidence('025'),
      'then a quantity target with no unit degrades to boolean',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{
                'target_kind': 'quantity',
                'target_value': 2000,
                'unit': null,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await schedules()).single;
        // A bare 2000 with no unit cannot be compared against a check-in value.
        expect(row['target_kind'], 'boolean');
        expect(row['target_value'], isNull);
      },
    );

    testWithEvidence(
      _evidence('026'),
      'then a missing start date falls back to the effective key',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            payload: schedulePayload(
              overrides: <String, Object?>{'start_date': null},
            ),
          ),
        ]);

        // `start_date` is NOT NULL and would be swallowed by OR IGNORE. The key the
        // version becomes effective on is the correct anchor for its own pattern.
        expect((await schedules()).single['start_date'], '2026-08-04');
      },
    );

    testWithEvidence(
      _evidence('027'),
      'then a schedule with no habit or no effective key is skipped and the '
      'healthy change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          scheduleChange(
            id: 'no-habit',
            payload: <String, Object?>{
              'effective_occurrence_key': '2026-08-04',
            },
          ),
          scheduleChange(
            id: 'no-key',
            payload: <String, Object?>{'habit_id': _habitId},
          ),
          scheduleChange(id: 'healthy', serverSeq: 12),
        ]);

        expect(
          (await schedules()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );
  });

  // -------------------------------------------------------------------------
  // habit_occurrence
  // -------------------------------------------------------------------------

  Map<String, Object?> occurrencePayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'habit_id': _chainHabitId,
        'schedule_version_id': _seedScheduleId,
        'occurrence_key': '2026-08-05',
        'anchor_date': '2026-08-05',
        'status': 'completed',
        'normalized_total': 3,
        'is_paused': false,
        'closed_at_utc': 1700000000,
        'source_commit_seq': 12,
        ...?overrides,
      };

  RemoteChange occurrenceChange({
    String id = 'occ-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'habit_occurrence',
    id: id,
    payload: payload ?? occurrencePayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled habit_occurrence lands on the device', () {
    testWithEvidence(
      _evidence('028'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 24)]);

        final Map<String, Object?> row = (await occurrences()).single;
        expect(row['habit_id'], _chainHabitId);
        expect(row['schedule_version_id'], _seedScheduleId);
        expect(row['occurrence_key'], '2026-08-05');
        expect(row['anchor_date'], '2026-08-05');
        expect(row['status'], 'completed');
        expect(row['normalized_total'], 3);
        expect(row['is_paused'], 0);
        expect(row['closed_at_utc'], 1700000000);
        expect(row['source_commit_seq'], 12);
        expect(row['created_at_utc'], 24);
        expect(row['updated_at_utc'], 24);
      },
    );

    testWithEvidence(
      _evidence('029'),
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
      _evidence('030'),
      'then a later change with the same id advances the projection',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          occurrenceChange(
            serverSeq: 70,
            payload: occurrencePayload(
              overrides: <String, Object?>{
                'status': 'missed',
                'normalized_total': 0,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await occurrences()).single;
        // The row is a projection, not a fact: the local writer rewrites status and
        // total on every check-in, skip and close. Keeping the first snapshot
        // forever — which is what INSERT OR IGNORE did — means a habit ticked on
        // the phone stays `open` on the laptop even though the check-in row itself
        // arrived. Last-writer-wins is the only reading that lets the two agree.
        expect(row['status'], 'missed');
        expect(row['normalized_total'], 0);
        // The insert stamp is still the first one: a projection advance is not a
        // new row.
        expect(row['created_at_utc'], 1);
        expect(row['updated_at_utc'], 70);
      },
    );

    testWithEvidence(
      _evidence('031'),
      'then an unknown status falls back to open',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{'status': 'partial'},
            ),
          ),
        ]);

        expect((await occurrences()).single['status'], 'open');
      },
    );

    testWithEvidence(
      _evidence('032'),
      'then a negative normalized total is floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{'normalized_total': -5},
            ),
          ),
        ]);

        // `normalized_total >= 0` is a CHECK. A negative total has no meaning
        // against a target, and OR IGNORE would drop the whole day silently.
        expect((await occurrences()).single['normalized_total'], 0);
      },
    );

    testWithEvidence(
      _evidence('033'),
      'then a missing anchor date falls back to the occurrence key',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            payload: occurrencePayload(
              overrides: <String, Object?>{'anchor_date': null},
            ),
          ),
        ]);

        // `anchor_date` is NOT NULL and decides whether the occurrence falls inside
        // a pause span; for a dated schedule it is the occurrence key itself.
        expect((await occurrences()).single['anchor_date'], '2026-08-05');
      },
    );

    testWithEvidence(
      _evidence('034'),
      'then an occurrence missing its identity is skipped and the healthy '
      'change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          occurrenceChange(
            id: 'no-habit',
            payload: <String, Object?>{
              'schedule_version_id': _seedScheduleId,
              'occurrence_key': '2026-08-06',
            },
          ),
          occurrenceChange(
            id: 'no-version',
            payload: <String, Object?>{
              'habit_id': _chainHabitId,
              'occurrence_key': '2026-08-07',
            },
          ),
          occurrenceChange(
            id: 'no-key',
            payload: <String, Object?>{
              'habit_id': _chainHabitId,
              'schedule_version_id': _seedScheduleId,
            },
          ),
          occurrenceChange(id: 'healthy', serverSeq: 13),
        ]);

        expect(
          (await occurrences()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('035'),
      'then a delete does not remove the occurrence',
      () async {
        await applyPage(<RemoteChange>[occurrenceChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          occurrenceChange(serverSeq: 4, delete: true),
        ]);

        expect(await occurrences(), hasLength(1));
      },
    );
  });

  // -------------------------------------------------------------------------
  // habit_checkin
  // -------------------------------------------------------------------------

  Map<String, Object?> checkinPayload({
    String logicalId = 'logical-1',
    Map<String, Object?>? overrides,
  }) => <String, Object?>{
    'habit_id': _chainHabitId,
    'occurrence_id': _seedOccurrenceId,
    'logical_id': logicalId,
    'event_kind': 'value',
    'raw_value': 1.5,
    'raw_unit': 'l',
    'normalized_value': 1500,
    'note': 'after the run',
    'recorded_at_utc': 1700000200,
    'version': 2,
    'supersedes_id': null,
    'is_current': true,
    ...?overrides,
  };

  RemoteChange checkinChange({
    String id = 'chk-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'habit_checkin',
    id: id,
    payload: payload ?? checkinPayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled habit_checkin lands on the device', () {
    testWithEvidence(
      _evidence('036'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[checkinChange(serverSeq: 26)]);

        final Map<String, Object?> row = (await checkins()).single;
        expect(row['habit_id'], _chainHabitId);
        expect(row['occurrence_id'], _seedOccurrenceId);
        expect(row['logical_id'], 'logical-1');
        expect(row['event_kind'], 'value');
        expect(row['raw_value'], 1.5);
        expect(row['raw_unit'], 'l');
        expect(row['normalized_value'], 1500);
        expect(row['note'], 'after the run');
        expect(row['version'], 2);
        expect(row['is_current'], 1);
        expect(row['created_at_utc'], 26);
      },
    );

    testWithEvidence(
      _evidence('037'),
      'then the observation instant is the payload one, not the server sequence',
      () async {
        await applyPage(<RemoteChange>[checkinChange(serverSeq: 90)]);

        // When the user checked in is a fact about the originating device.
        // Restamping it would move the observation into a different day and change
        // which occurrence a streak calculation credits.
        expect((await checkins()).single['recorded_at_utc'], 1700000200);
      },
    );

    testWithEvidence(
      _evidence('038'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange checkin = checkinChange();

        await applyPage(<RemoteChange>[checkin]);
        final List<Map<String, Object?>> first = await checkins();
        await applyPage(<RemoteChange>[checkin]);

        expect(await checkins(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('039'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[checkinChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          checkinChange(
            serverSeq: 60,
            payload: checkinPayload(
              overrides: <String, Object?>{
                'raw_value': 9.0,
                'normalized_value': 9000,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await checkins()).single;
        // The check-in log is append-only: a correction inserts a superseding
        // record and flips the old one's `is_current`. Rewriting the old record in
        // place would erase the fact that the user corrected themselves.
        expect(row['raw_value'], 1.5);
        expect(row['normalized_value'], 1500);
      },
    );

    testWithEvidence(
      _evidence('040'),
      'then a correction supersedes the record it replaces',
      () async {
        await applyPage(<RemoteChange>[
          checkinChange(id: 'chk-first', serverSeq: 1),
          checkinChange(
            id: 'chk-second',
            serverSeq: 2,
            payload: checkinPayload(
              logicalId: 'logical-2',
              overrides: <String, Object?>{
                'event_kind': 'correct',
                'version': 3,
                'supersedes_id': 'chk-first',
              },
            ),
          ),
        ]);

        final List<Map<String, Object?>> written = await checkins();
        expect(written, hasLength(2));
        // The supersedes chain is how a consistency calculation knows which
        // observation to count; losing it would double-count the correction.
        expect(
          written.firstWhere(
            (Map<String, Object?> r) => r['id'] == 'chk-second',
          )['supersedes_id'],
          'chk-first',
        );
      },
    );

    testWithEvidence(
      _evidence('041'),
      'then an unknown event kind falls back to a plain true check-in',
      () async {
        await applyPage(<RemoteChange>[
          checkinChange(
            payload: checkinPayload(
              overrides: <String, Object?>{'event_kind': 'skipped'},
            ),
          ),
        ]);

        // The CHECK admits four kinds. An unrepaired fifth is dropped by OR IGNORE
        // and the observation would vanish from the streak entirely.
        expect((await checkins()).single['event_kind'], 'true');
      },
    );

    testWithEvidence(
      _evidence('042'),
      'then negative observed and normalized values are floored at zero',
      () async {
        await applyPage(<RemoteChange>[
          checkinChange(
            payload: checkinPayload(
              overrides: <String, Object?>{
                'raw_value': -2.0,
                'normalized_value': -2000,
              },
            ),
          ),
        ]);

        final Map<String, Object?> row = (await checkins()).single;
        // Both carry a nonnegative CHECK: you cannot drink minus two litres, and a
        // negative amount would subtract from a daily total.
        expect(row['raw_value'], 0.0);
        expect(row['normalized_value'], 0);
      },
    );

    testWithEvidence(
      _evidence('043'),
      'then a non-positive version is lifted to one',
      () async {
        await applyPage(<RemoteChange>[
          checkinChange(
            payload: checkinPayload(overrides: <String, Object?>{'version': 0}),
          ),
        ]);

        expect((await checkins()).single['version'], 1);
      },
    );

    testWithEvidence(
      _evidence('044'),
      'then a check-in missing its identity is skipped and the healthy change '
      'on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          checkinChange(
            id: 'no-habit',
            payload: <String, Object?>{
              'occurrence_id': _seedOccurrenceId,
              'logical_id': 'l-a',
            },
          ),
          checkinChange(
            id: 'no-occurrence',
            payload: <String, Object?>{
              'habit_id': _chainHabitId,
              'logical_id': 'l-b',
            },
          ),
          checkinChange(
            id: 'no-logical',
            payload: <String, Object?>{
              'habit_id': _chainHabitId,
              'occurrence_id': _seedOccurrenceId,
            },
          ),
          checkinChange(id: 'healthy', serverSeq: 14),
        ]);

        expect(
          (await checkins()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('045'),
      'then a delete does not remove the immutable observation',
      () async {
        await applyPage(<RemoteChange>[checkinChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          checkinChange(serverSeq: 4, delete: true),
        ]);

        expect(await checkins(), hasLength(1));
      },
    );
  });

  // -------------------------------------------------------------------------
  // habit_pause
  // -------------------------------------------------------------------------

  Map<String, Object?> pausePayload({Map<String, Object?>? overrides}) =>
      <String, Object?>{
        'habit_id': _habitId,
        'start_date': '2026-08-10',
        'end_date': '2026-08-20',
        'reason': 'travelling',
        ...?overrides,
      };

  RemoteChange pauseChange({
    String id = 'pause-1',
    Map<String, Object?>? payload,
    int serverSeq = 10,
    bool delete = false,
  }) => change(
    entityType: 'habit_pause',
    id: id,
    payload: payload ?? pausePayload(),
    serverSeq: serverSeq,
    delete: delete,
  );

  group('a pulled habit_pause lands on the device', () {
    testWithEvidence(
      _evidence('046'),
      'then an insert writes every replicated field',
      () async {
        await applyPage(<RemoteChange>[pauseChange(serverSeq: 28)]);

        final Map<String, Object?> row = (await pauses()).single;
        expect(row['habit_id'], _habitId);
        expect(row['start_date'], '2026-08-10');
        expect(row['end_date'], '2026-08-20');
        expect(row['reason'], 'travelling');
        expect(row['created_at_utc'], 28);
      },
    );

    testWithEvidence(
      _evidence('047'),
      'then an open-ended pause keeps a null end date',
      () async {
        await applyPage(<RemoteChange>[
          pauseChange(
            payload: pausePayload(
              overrides: <String, Object?>{'end_date': null},
            ),
          ),
        ]);

        // An ongoing pause has no end yet. Inventing one would resume the habit on
        // this device while it is still paused on the other.
        expect((await pauses()).single['end_date'], isNull);
      },
    );

    testWithEvidence(
      _evidence('048'),
      'then re-applying the same change changes nothing',
      () async {
        final RemoteChange pause = pauseChange();

        await applyPage(<RemoteChange>[pause]);
        final List<Map<String, Object?>> first = await pauses();
        await applyPage(<RemoteChange>[pause]);

        expect(await pauses(), equals(first));
      },
    );

    testWithEvidence(
      _evidence('049'),
      'then a later change with the same id does not overwrite the first',
      () async {
        await applyPage(<RemoteChange>[pauseChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          pauseChange(
            serverSeq: 40,
            payload: pausePayload(
              overrides: <String, Object?>{'end_date': '2026-09-30'},
            ),
          ),
        ]);

        // A pause span is a historical fact that decides which occurrences were
        // ineligible for the streak. Extending it retroactively would rewrite past
        // consistency numbers.
        expect((await pauses()).single['end_date'], '2026-08-20');
      },
    );

    testWithEvidence(
      _evidence('050'),
      'then an end date before the start collapses onto the start',
      () async {
        await applyPage(<RemoteChange>[
          pauseChange(
            payload: pausePayload(
              overrides: <String, Object?>{'end_date': '2026-08-01'},
            ),
          ),
        ]);

        final Map<String, Object?> row = (await pauses()).single;
        // `end_date >= start_date` is a CHECK, and OR IGNORE would drop the pause
        // entirely — so a habit the user paused would keep marking days missed.
        // Collapsing to a single-day pause is the smallest span the payload can
        // honestly mean.
        expect(row['start_date'], '2026-08-10');
        expect(row['end_date'], '2026-08-10');
      },
    );

    testWithEvidence(
      _evidence('051'),
      'then a pause with no habit or no start date is skipped and the healthy '
      'change on the same page still applies',
      () async {
        await applyPage(<RemoteChange>[
          pauseChange(
            id: 'no-habit',
            payload: <String, Object?>{'start_date': '2026-08-10'},
          ),
          pauseChange(
            id: 'no-start',
            payload: <String, Object?>{'habit_id': _habitId},
          ),
          pauseChange(id: 'healthy', serverSeq: 15),
        ]);

        expect(
          (await pauses()).map((Map<String, Object?> r) => r['id']),
          unorderedEquals(<Object?>['healthy']),
        );
      },
    );

    testWithEvidence(
      _evidence('052'),
      'then a delete does not remove the pause span',
      () async {
        await applyPage(<RemoteChange>[pauseChange(serverSeq: 1)]);

        await applyPage(<RemoteChange>[
          pauseChange(serverSeq: 4, delete: true),
        ]);

        expect(await pauses(), hasLength(1));
      },
    );
  });
}
