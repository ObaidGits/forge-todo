/// Two-device convergence for the recurring-task family (R-SYNC-002,
/// R-SYNC-003, R-TASK-005, R-TASK-006, R-TASK-007).
///
/// Device A runs real commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// device B through the real typed appliers. Then every replicated table is
/// compared column by column.
///
/// This is the test that catches producer/applier disagreement, which no
/// single-sided applier test can. Two examples it caught on first run:
///
///  * the `recurrence_rule` producer emitted the COMMAND canonical shape
///    (`start`, `timezone`, `time_of_day`, and `RecurrenceEnd.toString()` under
///    `end`) while the applier reads column names (`start_date`, `timezone_id`,
///    `time_of_day_seconds`, `count_limit`/`until_date`). Every replicated rule
///    therefore lost its weekdays, its timezone, its time of day and its
///    COUNT/UNTIL bound, and silently became a plain interval repeat in UTC;
///  * `task_occurrence`/`task_occurrence_event` had appliers but no producer at
///    all, so a recurring task arrived on the second device with no
///    materialized occurrence — and "complete" there failed with
///    `recurrence.no_open_occurrence`.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-TASK-005, R-TASK-006,
/// R-TASK-007**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/tasks/application/recurrence_commands.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_edit.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_end.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_frequency.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_rule.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_weekday.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';

import '../../helpers/evidence.dart';
import '../schema/schema_test_database.dart';
import '../tasks/recurrence_test_support.dart';
import 'two_device_convergence_support.dart';

const List<String> _replicatedTables = <String>[
  'tasks',
  'recurrence_rules',
  'task_occurrences',
  'task_occurrence_events',
];

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-TASK-005'),
    RequirementId('R-TASK-006'),
    RequirementId('R-TASK-007'),
  ],
);

void main() {
  late RecurrenceHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await RecurrenceHarness.open();
    profileId = deviceA.profileId.value;

    // Device B is a second, independent database. It is seeded with the same
    // profile and life area only — everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await deviceB.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc) VALUES (?, ?, ?, ?, ?, 1, 0, 0)',
      <Object?>['area-1', profileId, 'Area', 'area', 'a0'],
    );
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: taskRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(taskRemoteAppliers(ProfileId(profileId)));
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

  Future<TaskId> createTask(String seed) async {
    final Result<dynamic> created = await deviceA.tasks.create(
      commandId: deviceA.nextCommandId('create-$seed'),
      profileId: deviceA.profileId,
      input: CreateTaskInput(
        lifeAreaId: deviceA.lifeAreaId,
        title: 'Recurring $seed',
      ),
    );
    expect(created, isA<Success<dynamic>>(), reason: '$created');
    final List<Map<String, Object?>> rows = await deviceA.rows(
      'SELECT id FROM tasks WHERE profile_id = ? ORDER BY created_at_utc DESC '
      'LIMIT 1',
      <Object?>[profileId],
    );
    return TaskId(rows.single['id']! as String);
  }

  // A rule that exercises every field the producer must carry: a non-default
  // interval, explicit weekdays, a real IANA zone, a time of day, and a COUNT
  // bound. A rule with all-default fields would pass even with the field-name
  // mismatch this test exists to catch.
  final RecurrenceRule richRule = RecurrenceRule(
    frequency: RecurrenceFrequency.weekly,
    start: LocalDate.parse('2024-06-03'),
    timezoneId: 'Asia/Kolkata',
    interval: 2,
    byWeekdays: <RecurrenceWeekday>{
      RecurrenceWeekday.monday,
      RecurrenceWeekday.wednesday,
    },
    timeOfDay: LocalTime.fromSecondsOfDay(9 * 3600 + 30 * 60),
    end: RecurrenceEnd.count(6),
  );

  group('a recurring task replicates to a second device', () {
    testWithEvidence(
      _evidence('SET-RECURRENCE'),
      'setting a recurrence puts the rule and its first occurrence on device B',
      () async {
        final TaskId taskId = await createTask('a');
        final Result<dynamic> set = await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-a'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        expect(set, isA<Success<dynamic>>(), reason: '$set');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('RULE-FIELDS-SURVIVE'),
      'the replicated rule keeps its weekdays, zone, time of day and count',
      () async {
        final TaskId taskId = await createTask('b');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-b'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        await replicateAToB();

        final Map<String, Object?> rule = (await tableSnapshot(
          deviceB,
          'recurrence_rules',
          profileId: profileId,
        )).single;
        // Stated as explicit values rather than only as "equals device A", so a
        // regression that dropped these on BOTH sides could not pass.
        expect(rule['by_weekdays'], 'MO,WE');
        expect(rule['timezone_id'], 'Asia/Kolkata');
        expect(rule['time_of_day_seconds'], 9 * 3600 + 30 * 60);
        expect(rule['count_limit'], 6);
        expect(rule['interval'], 2);
        expect(rule['start_date'], '2024-06-03');
        expect(rule['frequency'], 'weekly');
      },
    );

    testWithEvidence(
      _evidence('OCCURRENCE-ACTIONABLE-ON-B'),
      'device B receives an open occurrence, so the task is actionable there',
      () async {
        final TaskId taskId = await createTask('c');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-c'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        await replicateAToB();

        // Without a task_occurrence producer this list was empty, and
        // completing the occurrence on device B failed outright.
        final List<Map<String, Object?>> open = await tableSnapshot(
          deviceB,
          'task_occurrences',
          profileId: profileId,
        );
        expect(open, hasLength(1));
        expect(open.single['status'], 'open');
        expect(open.single['occurrence_timezone'], 'Asia/Kolkata');
      },
    );

    testWithEvidence(
      _evidence('COMPLETE-OCCURRENCE'),
      'completing an occurrence converges the projection and the event log',
      () async {
        final TaskId taskId = await createTask('d');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-d'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        final Result<dynamic> done = await deviceA.recurrence
            .completeOccurrence(
              commandId: deviceA.nextCommandId('done-d'),
              profileId: deviceA.profileId,
              taskId: taskId,
            );
        expect(done, isA<Success<dynamic>>(), reason: '$done');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> occurrences = await tableSnapshot(
          deviceB,
          'task_occurrences',
          profileId: profileId,
          orderBy: 'occurrence_key',
        );
        expect(occurrences, hasLength(2));
        expect(occurrences.first['status'], 'completed');
        expect(occurrences.last['status'], 'open');
      },
    );

    testWithEvidence(
      _evidence('EXCLUDE-OCCURRENCE'),
      'skipping one occurrence converges both devices',
      () async {
        final TaskId taskId = await createTask('e');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-e'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        final Result<dynamic> edited = await deviceA.recurrence.editRecurrence(
          commandId: deviceA.nextCommandId('skip-e'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: EditRecurrenceInput(
            scope: RecurrenceEditScope.thisOccurrence,
            fromOccurrenceKey: LocalDate.parse('2024-06-03'),
          ),
        );
        expect(edited, isA<Success<dynamic>>(), reason: '$edited');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('SPLIT-CLOSES-PREDECESSOR'),
      'a this-and-future edit closes the predecessor version on device B too',
      () async {
        final TaskId taskId = await createTask('f');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-f'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        final Result<dynamic> split = await deviceA.recurrence.editRecurrence(
          commandId: deviceA.nextCommandId('split-f'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: EditRecurrenceInput(
            scope: RecurrenceEditScope.thisAndFuture,
            fromOccurrenceKey: LocalDate.parse('2024-06-17'),
            newRule: RecurrenceRule(
              frequency: RecurrenceFrequency.daily,
              start: LocalDate.parse('2024-06-17'),
              timezoneId: 'Asia/Kolkata',
            ),
          ),
        );
        expect(split, isA<Success<dynamic>>(), reason: '$split');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        // Exactly one version may be open. If the predecessor's close did not
        // replicate, device B would resolve the SUPERSEDED rule as the live one
        // and keep generating the old pattern.
        final List<Map<String, Object?>> rules = await tableSnapshot(
          deviceB,
          'recurrence_rules',
          profileId: profileId,
          orderBy: 'version',
        );
        expect(rules, hasLength(2));
        expect(rules.first['closed_at_occurrence_key'], '2024-06-17');
        expect(rules.last['closed_at_occurrence_key'], isNull);
      },
    );

    testWithEvidence(
      _evidence('UNDO'),
      'undoing the last occurrence change converges both devices',
      () async {
        final TaskId taskId = await createTask('g');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-g'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        await deviceA.recurrence.completeOccurrence(
          commandId: deviceA.nextCommandId('done-g'),
          profileId: deviceA.profileId,
          taskId: taskId,
        );
        final Result<dynamic> undone = await deviceA.recurrence
            .undoLastOccurrenceChange(
              commandId: deviceA.nextCommandId('undo-g'),
              profileId: deviceA.profileId,
              taskId: taskId,
            );
        expect(undone, isA<Success<dynamic>>(), reason: '$undone');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        final TaskId taskId = await createTask('h');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-h'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );
        await deviceA.recurrence.completeOccurrence(
          commandId: deviceA.nextCommandId('done-h'),
          profileId: deviceA.profileId,
          taskId: taskId,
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
        final TaskId taskId = await createTask('i');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-i'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );

        // Entity types delivered in reverse (occurrence, then rule, then
        // task) while each type keeps its own internal order. Applied as-is
        // every child violates a foreign key, and since SQLite's OR IGNORE does
        // not cover foreign keys that would abort the whole page.
        //
        // Order WITHIN a type is preserved deliberately. Two changes to the same
        // row are ordered by causality on the server; reversing those is not a
        // recoverable delivery problem but a corrupted feed, and last-writer-wins
        // would then correctly — and unavoidably — settle on the older value.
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
        final TaskId taskId = await createTask('j');
        await deviceA.recurrence.setRecurrence(
          commandId: deviceA.nextCommandId('set-j'),
          profileId: deviceA.profileId,
          taskId: taskId,
          input: SetRecurrenceInput(rule: richRule),
        );

        // Drop the rule, keeping the occurrence that depends on it. Throwing
        // here would leave the cursor unadvanced; the same page would be
        // refetched and split identically forever, so one orphan row would cost
        // all future replication.
        final List<RemoteChange> withoutRule = asRemoteChanges(
          await readOutboxWire(deviceA.db, profileId),
        ).where((RemoteChange c) => c.entityType != 'recurrence_rule').toList();
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, withoutRule);
        }, origin: WriteOrigin.remoteApply);

        // `setRecurrence` enqueues task + rule + first occurrence and no
        // occurrence event, so the occurrence is the only orphan.
        expect(deferred.map((RemoteChange c) => c.entityType).toSet(), <String>{
          'task_occurrence',
        });
        // The task itself still applied: one unresolvable child does not hold
        // back the rest of the page.
        expect(
          await tableSnapshot(deviceB, 'tasks', profileId: profileId),
          hasLength(1),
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
