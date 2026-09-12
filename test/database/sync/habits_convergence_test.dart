/// Two-device convergence for the habits family (R-SYNC-002, R-SYNC-003,
/// R-HABIT-003, R-HABIT-004, R-HABIT-005).
///
/// Device A runs real commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// device B through the real typed appliers. Then every replicated table is
/// compared column by column.
///
/// This is the test that catches producer/applier disagreement, which no
/// single-sided applier test can. What it caught on first run:
///
///  * `habit_occurrence`, `habit_checkin` and `habit_pause` had appliers but no
///    producer at all, so ticking a habit on the phone never reached the laptop:
///    the day stayed `open` there forever;
///  * the `habit_schedule` producer emitted the COMMAND canonical key
///    `effective` and nothing else about the rule, while the applier reads
///    `effective_occurrence_key` plus the frequency/target columns — so the
///    applier's own guard skipped every schedule version and no habit on the
///    second device had the version its occurrences reference;
///  * the replicated habit's `current_schedule_version_id` stayed pinned to the
///    superseded version after a schedule edit, so device B kept generating the
///    old cadence.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-HABIT-003, R-HABIT-004,
/// R-HABIT-005**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/habits/application/habit_commands.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';
import 'package:forge/features/habits/domain/habit_target.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../../helpers/evidence.dart';
import '../habits/habit_test_support.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';
import 'two_device_convergence_support.dart';

const List<String> _replicatedTables = <String>[
  'habits',
  'habit_schedules',
  'habit_occurrences',
  'habit_checkins',
  'habit_pauses',
];

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-HABIT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-HABIT-003'),
    RequirementId('R-HABIT-004'),
    RequirementId('R-HABIT-005'),
  ],
);

void main() {
  late HabitHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await HabitHarness.open(initialUtc: DateTime.utc(2024, 6, 3, 9));
    profileId = deviceA.profileId.value;

    // Device B is a second, independent database. It is seeded with the same
    // profile and life area only — everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await insertLifeArea(deviceB, profileId, id: deviceA.lifeAreaId.value);
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: habitRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(
      habitRemoteAppliers(ProfileId(profileId)),
    );
  });

  tearDown(() async {
    await deviceA.close();
    await deviceB.close();
  });

  /// Replays every operation currently in device A's outbox onto device B and
  /// returns the changes that could not be applied.
  Future<List<RemoteChange>> replicateAToB() async {
    final List<RemoteChange> changes = asRemoteChanges(
      await readOutboxWire(deviceA.db, profileId),
    );
    late List<RemoteChange> deferred;
    await unitOfWorkB.transaction<void>((TransactionSession session) async {
      deferred = await appliersB.applyAll(session, changes);
    }, origin: WriteOrigin.remoteApply);
    return deferred;
  }

  /// Asserts every replicated table is identical on both devices.
  Future<void> expectConverged() async {
    for (final String table in _replicatedTables) {
      final String report = describeDivergence(
        table,
        await tableSnapshot(deviceA.db, table, profileId: profileId),
        await tableSnapshot(deviceB, table, profileId: profileId),
      );
      expect(report, isEmpty, reason: report);
    }
  }

  // A rule that exercises every field the producer must carry: a non-default
  // interval, explicit weekdays, a real IANA zone and a non-Monday week start.
  // An all-default rule would pass even with the field-name mismatch this test
  // exists to catch.
  HabitScheduleRule richRule() => HabitScheduleRule(
    frequency: HabitFrequency.weekly,
    scheduleKind: HabitScheduleKind.dated,
    start: LocalDate(2024, 6, 3),
    timezoneId: 'Asia/Kolkata',
    interval: 2,
    weekdays: <int>{DateTime.monday, DateTime.wednesday},
    weekStart: DateTime.sunday,
  );

  Future<HabitId> createHabit(
    String seed, {
    HabitTarget? target,
    HabitScheduleRule? rule,
  }) async {
    final HabitId habitId = HabitId('habit-$seed');
    final Result<Object> created = await deviceA.service.createHabit(
      commandId: deviceA.nextCommandId('create-$seed'),
      profileId: deviceA.profileId,
      habitId: habitId,
      input: CreateHabitInput(
        lifeAreaId: deviceA.lifeAreaId.value,
        title: 'Habit $seed',
        rule: rule ?? richRule(),
        target: target ?? HabitTarget.boolean(),
        rank: 'm',
      ),
    );
    expect(created, isA<Success<Object>>(), reason: '$created');
    return habitId;
  }

  group('a habit replicates to a second device', () {
    testWithEvidence(
      _evidence('CREATE'),
      'creating a habit puts its schedule and first occurrence on device B',
      () async {
        await createHabit('a');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('SCHEDULE-FIELDS-SURVIVE'),
      'the replicated schedule keeps its weekdays, zone, interval and target',
      () async {
        await createHabit('b', target: HabitTarget.count(3));
        await replicateAToB();

        final Map<String, Object?> schedule = (await tableSnapshot(
          deviceB,
          'habit_schedules',
          profileId: profileId,
        )).single;
        // Stated as explicit values rather than only as "equals device A", so a
        // regression that dropped these on BOTH sides could not pass.
        expect(schedule['weekdays'], '1,3');
        expect(schedule['timezone_id'], 'Asia/Kolkata');
        expect(schedule['interval'], 2);
        expect(schedule['week_start'], DateTime.sunday);
        expect(schedule['frequency'], 'weekly');
        expect(schedule['schedule_kind'], 'dated');
        expect(schedule['start_date'], '2024-06-03');
        expect(schedule['effective_occurrence_key'], '2024-06-03');
        expect(schedule['target_kind'], 'count');
        expect(schedule['target_value'], 3);
      },
    );

    testWithEvidence(
      _evidence('CHECKIN-SHOWS-AS-TICKED'),
      'a habit ticked on device A reads as completed on device B',
      () async {
        final HabitId habitId = await createHabit('c');
        final Result<Object> ticked = await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-c'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.booleanTrue,
          ),
        );
        expect(ticked, isA<Success<Object>>(), reason: '$ticked');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // The point of the whole exercise: the check-in row alone is not enough,
        // because nothing on the receiving device recomputes the projection from
        // the log. Without the occurrence op the day stays `open` here and the
        // habit looks unticked on the other machine.
        final List<Map<String, Object?>> occurrences = await tableSnapshot(
          deviceB,
          'habit_occurrences',
          profileId: profileId,
        );
        expect(occurrences, hasLength(1));
        expect(occurrences.single['status'], 'completed');
        expect(
          await tableSnapshot(deviceB, 'habit_checkins', profileId: profileId),
          hasLength(1),
        );
      },
    );

    testWithEvidence(
      _evidence('COUNT-TOTAL-SURVIVES'),
      'a partial numeric total converges instead of resetting to zero',
      () async {
        final HabitId habitId = await createHabit(
          'd',
          target: HabitTarget.count(3),
        );
        for (int i = 0; i < 2; i++) {
          final Result<Object> ticked = await deviceA.service.checkIn(
            commandId: deviceA.nextCommandId('count-d-$i'),
            profileId: deviceA.profileId,
            habitId: habitId,
            input: CheckInInput(
              onDate: LocalDate(2024, 6, 3),
              kind: ObservationInputKind.value,
              rawValue: 1,
            ),
          );
          expect(ticked, isA<Success<Object>>(), reason: '$ticked');
        }

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> occurrence = (await tableSnapshot(
          deviceB,
          'habit_occurrences',
          profileId: profileId,
        )).single;
        // Two of three: an `INSERT OR IGNORE` applier would hold the total at the
        // value the FIRST snapshot carried and the progress bar would disagree
        // between devices.
        expect(occurrence['normalized_total'], 2);
        expect(occurrence['status'], 'open');
      },
    );

    testWithEvidence(
      _evidence('CORRECTION-RETIRES-PRIOR'),
      'a corrected observation leaves exactly one current record on device B',
      () async {
        final HabitId habitId = await createHabit(
          'e',
          target: HabitTarget.count(5),
        );
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('count-e'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.value,
            rawValue: 2,
          ),
        );
        final List<Map<String, Object?>> before = await deviceA.rows(
          'SELECT logical_id FROM habit_checkins WHERE profile_id = ?',
          <Object?>[profileId],
        );
        final Result<Object> corrected = await deviceA.service
            .correctObservation(
              commandId: deviceA.nextCommandId('correct-e'),
              profileId: deviceA.profileId,
              habitId: habitId,
              input: CorrectObservationInput(
                logicalId: before.single['logical_id']! as String,
                kind: ObservationInputKind.value,
                rawValue: 4,
              ),
            );
        expect(corrected, isA<Success<Object>>(), reason: '$corrected');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> checkins = await tableSnapshot(
          deviceB,
          'habit_checkins',
          profileId: profileId,
          orderBy: 'version',
        );
        expect(checkins, hasLength(2));
        // Without the superseded record's flipped flag replicating, both records
        // stay current here and the day counts 2 + 4 instead of 4.
        expect(checkins.first['is_current'], 0);
        expect(checkins.last['is_current'], 1);
        expect(checkins.last['supersedes_id'], checkins.first['id']);
      },
    );

    testWithEvidence(
      _evidence('RETRACTION-APPLIES-ALONE'),
      'the retirement of a superseded record applies without its replacement',
      () async {
        final HabitId habitId = await createHabit('n');
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-n'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.booleanTrue,
          ),
        );
        final List<Map<String, Object?>> first = await deviceA.rows(
          'SELECT id, logical_id FROM habit_checkins WHERE profile_id = ?',
          <Object?>[profileId],
        );
        final String priorId = first.single['id']! as String;
        await deviceA.service.correctObservation(
          commandId: deviceA.nextCommandId('correct-n'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CorrectObservationInput(
            logicalId: first.single['logical_id']! as String,
            kind: ObservationInputKind.booleanTrue,
          ),
        );

        // A page boundary between the retirement and its replacement. The
        // replacement is what normally clears the prior record's flag as a side
        // effect, so this is the delivery that proves the retirement is applied on
        // its own merit. Until it is, device B still counts the observation the
        // user retracted.
        final List<RemoteChange> all = asRemoteChanges(
          await readOutboxWire(deviceA.db, profileId),
        );
        final List<RemoteChange> withoutReplacement = all
            .where(
              (RemoteChange c) =>
                  c.entityType != 'habit_checkin' || c.entityId == priorId,
            )
            .toList();
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, withoutReplacement);
        }, origin: WriteOrigin.remoteApply);

        expect(deferred, isEmpty);
        final List<Map<String, Object?>> onB = await tableSnapshot(
          deviceB,
          'habit_checkins',
          profileId: profileId,
        );
        expect(onB, hasLength(1));
        expect(onB.single['id'], priorId);
        expect(onB.single['is_current'], 0);
      },
    );

    testWithEvidence(
      _evidence('STALE-PAGE-REDELIVERY-DOES-NOT-WEDGE'),
      're-delivering a superseded record on its own does not abort the page',
      () async {
        final HabitId habitId = await createHabit('o');
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-o'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.booleanTrue,
          ),
        );
        final List<Map<String, Object?>> first = await deviceA.rows(
          'SELECT id, logical_id FROM habit_checkins WHERE profile_id = ?',
          <Object?>[profileId],
        );
        final String priorId = first.single['id']! as String;
        await deviceA.service.correctObservation(
          commandId: deviceA.nextCommandId('correct-o'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CorrectObservationInput(
            logicalId: first.single['logical_id']! as String,
            kind: ObservationInputKind.booleanTrue,
          ),
        );
        await replicateAToB();

        // Delivery is at-least-once per page, so the page that first carried the
        // observation — while it was still current — can arrive again after the
        // correction has landed. Two records claiming `is_current = 1` for one
        // logical observation violate `ux_habit_checkins_current`, and unlike a
        // dropped INSERT a violating UPDATE raises: that aborts the page, the
        // cursor never advances, and the same page is refetched forever.
        final List<RemoteChange> stalePage = <RemoteChange>[
          asRemoteChanges(
            await readOutboxWire(deviceA.db, profileId),
          ).firstWhere((RemoteChange c) => c.entityId == priorId),
        ];
        expect(stalePage.single.payload['is_current'], true);
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, stalePage);
        }, origin: WriteOrigin.remoteApply);

        expect(deferred, isEmpty);
        final List<QueryRow> current = await deviceB
            .customSelect(
              'SELECT COUNT(*) AS c FROM habit_checkins '
              'WHERE profile_id = ? AND is_current = 1',
              variables: <Variable<Object>>[Variable<String>(profileId)],
            )
            .get();
        expect(current.single.data['c'], 1);
      },
    );

    testWithEvidence(
      _evidence('SKIP'),
      'skipping a day converges both devices',
      () async {
        final HabitId habitId = await createHabit('f');
        final Result<Object> skipped = await deviceA.service.skipOccurrence(
          commandId: deviceA.nextCommandId('skip-f'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: SkipOccurrenceInput(
            onDate: LocalDate(2024, 6, 3),
            reason: 'ill',
          ),
        );
        expect(skipped, isA<Success<Object>>(), reason: '$skipped');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
        expect(
          (await tableSnapshot(
            deviceB,
            'habit_occurrences',
            profileId: profileId,
          )).single['status'],
          'skipped',
        );
      },
    );

    testWithEvidence(
      _evidence('CLOSE-MARKS-MISSED'),
      'closing an unmet day marks it missed on device B too',
      () async {
        final HabitId habitId = await createHabit('g');
        final Result<Object> closed = await deviceA.service.closeOccurrence(
          commandId: deviceA.nextCommandId('close-g'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CloseOccurrenceInput(onDate: LocalDate(2024, 6, 3)),
        );
        expect(closed, isA<Success<Object>>(), reason: '$closed');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> occurrence = (await tableSnapshot(
          deviceB,
          'habit_occurrences',
          profileId: profileId,
        )).single;
        expect(occurrence['status'], 'missed');
        expect(occurrence['closed_at_utc'], isNotNull);
      },
    );

    testWithEvidence(
      _evidence('PAUSE'),
      'a pause span reaches device B, so the habit is paused on both',
      () async {
        final HabitId habitId = await createHabit('h');
        final Result<Object> paused = await deviceA.service.pauseHabit(
          commandId: deviceA.nextCommandId('pause-h'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: PauseHabitInput(
            startDate: LocalDate(2024, 6, 5),
            endDate: LocalDate(2024, 6, 12),
            reason: 'travelling',
          ),
        );
        expect(paused, isA<Success<Object>>(), reason: '$paused');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> pause = (await tableSnapshot(
          deviceB,
          'habit_pauses',
          profileId: profileId,
        )).single;
        // Without the span the other device keeps marking these days missed while
        // the user has explicitly paused the habit.
        expect(pause['start_date'], '2024-06-05');
        expect(pause['end_date'], '2024-06-12');
        expect(pause['reason'], 'travelling');
      },
    );

    testWithEvidence(
      _evidence('SCHEDULE-EDIT-CLOSES-PREDECESSOR'),
      'a schedule edit closes the predecessor and repoints the habit on B',
      () async {
        final HabitId habitId = await createHabit('i');
        final Result<Object> edited = await deviceA.service.editSchedule(
          commandId: deviceA.nextCommandId('edit-i'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: EditScheduleInput(
            effectiveKey: LocalDate(2024, 6, 17),
            rule: HabitScheduleRule(
              frequency: HabitFrequency.daily,
              scheduleKind: HabitScheduleKind.dated,
              start: LocalDate(2024, 6, 17),
              timezoneId: 'Asia/Kolkata',
            ),
            target: HabitTarget.boolean(),
          ),
        );
        expect(edited, isA<Success<Object>>(), reason: '$edited');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> schedules = await tableSnapshot(
          deviceB,
          'habit_schedules',
          profileId: profileId,
          orderBy: 'version',
        );
        expect(schedules, hasLength(2));
        // Exactly one version may be open. If the predecessor's close did not
        // replicate, device B would resolve the SUPERSEDED rule as the live one
        // and keep generating the old cadence.
        expect(schedules.first['closed_at_occurrence_key'], '2024-06-17');
        expect(schedules.last['closed_at_occurrence_key'], isNull);
        expect(
          (await tableSnapshot(
            deviceB,
            'habits',
            profileId: profileId,
          )).single['current_schedule_version_id'],
          schedules.last['id'],
        );
      },
    );

    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        final HabitId habitId = await createHabit(
          'j',
          target: HabitTarget.count(2),
        );
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-j'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.value,
            rawValue: 1,
          ),
        );
        await deviceA.service.pauseHabit(
          commandId: deviceA.nextCommandId('pause-j'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: PauseHabitInput(startDate: LocalDate(2024, 6, 20)),
        );

        await replicateAToB();
        final Map<String, List<Map<String, Object?>>> afterFirst =
            <String, List<Map<String, Object?>>>{
              for (final String t in _replicatedTables)
                t: await tableSnapshot(deviceB, t, profileId: profileId),
            };

        // A page can legitimately be re-delivered; appliers must be idempotent.
        await replicateAToB();
        for (final String t in _replicatedTables) {
          final String report = describeDivergence(
            t,
            afterFirst[t]!,
            await tableSnapshot(deviceB, t, profileId: profileId),
          );
          expect(report, isEmpty, reason: report);
        }
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('CHILD-BEFORE-PARENT-DEFERS'),
      'a child delivered before its parent is retried, not dropped or aborted',
      () async {
        final HabitId habitId = await createHabit('k');
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-k'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.booleanTrue,
          ),
        );

        // Entity types delivered in reverse (check-in, then occurrence, then
        // schedule, then habit) while each type keeps its own internal order.
        // Applied as-is every child violates a foreign key, and since SQLite's
        // OR IGNORE does not cover foreign keys that would abort the whole page.
        //
        // Order WITHIN a type is preserved deliberately. Two changes to the same
        // row are ordered by causality on the server; reversing those is not a
        // recoverable delivery problem but a corrupted feed.
        final List<RemoteChange> reordered = _reverseTypeGroups(
          asRemoteChanges(await readOutboxWire(deviceA.db, profileId)),
        );
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, reordered);
        }, origin: WriteOrigin.remoteApply);

        expect(deferred, isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('ORPHAN-CHILD-RETURNED-NOT-THROWN'),
      'a child whose parent never arrives is returned, so sync cannot wedge',
      () async {
        await createHabit('l');

        // Drop the schedule, keeping the occurrence that depends on it. Throwing
        // here would leave the cursor unadvanced; the same page would be refetched
        // and split identically forever, so one orphan row would cost all future
        // replication.
        final List<RemoteChange> withoutSchedule = asRemoteChanges(
          await readOutboxWire(deviceA.db, profileId),
        ).where((RemoteChange c) => c.entityType != 'habit_schedule').toList();
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, withoutSchedule);
        }, origin: WriteOrigin.remoteApply);

        expect(deferred.map((RemoteChange c) => c.entityType).toSet(), <String>{
          'habit_occurrence',
        });
        // The habit itself still applied: one unresolvable child does not hold
        // back the rest of the page.
        expect(
          await tableSnapshot(deviceB, 'habits', profileId: profileId),
          hasLength(1),
        );
      },
    );

    testWithEvidence(
      _evidence('SAME-DAY-DIFFERENT-IDS-CONVERGE'),
      'two devices that materialized the same day settle on one occurrence id',
      () async {
        final HabitId habitId = await createHabit('m');
        await deviceA.service.checkIn(
          commandId: deviceA.nextCommandId('tick-m'),
          profileId: deviceA.profileId,
          habitId: habitId,
          input: CheckInInput(
            onDate: LocalDate(2024, 6, 3),
            kind: ObservationInputKind.booleanTrue,
          ),
        );
        final List<Map<String, Object?>> onA = await deviceA.rows(
          'SELECT id, schedule_version_id, occurrence_key FROM '
          'habit_occurrences WHERE profile_id = ?',
          <Object?>[profileId],
        );
        final String remoteId = onA.single['id']! as String;

        // Device B independently materialized the same occurrence KEY under its
        // own uuid while offline. `habit_occurrences` is unique on
        // (profile_id, habit_id, occurrence_key) as well as on id, so an id-keyed
        // insert raises here — the row cannot simply be written.
        final String localId = 'zzzz-later-than-$remoteId';
        await replicateAToB();
        // Re-key device B's row and its check-in to a locally minted id, the state
        // it would hold had it materialized the day itself while offline. The two
        // statements are deferred because the check-in's composite FK is violated
        // between them, which is exactly why the applier has to cascade.
        await deviceB.transaction(() async {
          await deviceB.customStatement('PRAGMA defer_foreign_keys = ON');
          await deviceB.customStatement(
            'UPDATE habit_occurrences SET id = ? '
            'WHERE profile_id = ? AND id = ?',
            <Object?>[localId, profileId, remoteId],
          );
          await deviceB.customStatement(
            'UPDATE habit_checkins SET occurrence_id = ? '
            'WHERE profile_id = ? AND occurrence_id = ?',
            <Object?>[localId, profileId, remoteId],
          );
        });

        expect(await replicateAToB(), isEmpty);
        // min(localId, remoteId) survives: deterministic and order-independent,
        // so both devices settle on the same id from either direction.
        await expectConverged();
        expect(
          (await tableSnapshot(
            deviceB,
            'habit_occurrences',
            profileId: profileId,
          )).single['id'],
          remoteId,
        );
        expect(
          (await tableSnapshot(
            deviceB,
            'habit_checkins',
            profileId: profileId,
          )).single['occurrence_id'],
          remoteId,
        );
      },
    );
  });
}

/// Re-emits [changes] with the entity-type groups in reverse order of first
/// appearance, each group keeping its internal order.
///
/// This isolates the property under test — recovery from parent/child
/// misordering — from same-row reordering, which is not recoverable by design.
List<RemoteChange> _reverseTypeGroups(List<RemoteChange> changes) {
  final Map<String, List<RemoteChange>> byType = <String, List<RemoteChange>>{};
  for (final RemoteChange change in changes) {
    byType.putIfAbsent(change.entityType, () => <RemoteChange>[]).add(change);
  }
  return <RemoteChange>[
    for (final String type in byType.keys.toList().reversed) ...byType[type]!,
  ];
}
