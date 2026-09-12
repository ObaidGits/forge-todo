/// Two-device convergence for the planner family (R-SYNC-002, R-SYNC-003,
/// R-PLAN-002, R-PLAN-003, R-HOME-004).
///
/// Device A runs real commands through the real command bus. Its real
/// `outbox_mutations` rows — the exact bytes push would send — are replayed onto
/// device B through the real typed appliers. Then every replicated table is
/// compared column by column.
///
/// This is the test that catches producer/applier disagreement, which no
/// single-sided applier test can. What it caught on first run: `planning_close_item`
/// had an applier but no producer, so closing a day on one device replicated the
/// close's COUNTS and none of the items behind them. The other device showed
/// "3 of 4 completed" with nothing to open, and every later adjustment referred
/// to items it did not have.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-003, R-PLAN-002, R-PLAN-003,
/// R-HOME-004**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/planner/application/planner_commands.dart';
import 'package:forge/features/planner/domain/planning_period.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';
import 'package:forge/features/planner/domain/planning_reference_type.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_repository_factories.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

import '../../helpers/evidence.dart';
import '../planner/planner_test_support.dart';
import '../schema/schema_test_database.dart';
import '../tasks/task_test_support.dart';
import 'two_device_convergence_support.dart';

/// The comparison order for each replicated table.
///
/// `planning_close_items` has no `id` column — its identity is
/// `(profile_id, close_event_id, entity_type, entity_id)` — so it is compared in
/// that order instead of by id.
const Map<String, String> _orderBy = <String, String>{
  'planning_periods': 'id',
  'planning_entries': 'id',
  'planning_close_events': 'id',
  'planning_close_items': 'close_event_id, entity_type, entity_id',
  'planning_close_adjustments': 'id',
};

/// Columns excluded from the comparison, beyond the two local timestamps the
/// harness already drops.
///
/// Each one is a pointer into a table that is NOT replicated — the activity
/// journal and the durable command receipts are per-device — so it cannot agree
/// across devices and must not: copying a foreign device's command id would
/// claim a receipt this device never issued. Everything else about these rows is
/// compared.
const Map<String, Set<String>> _localOnlyColumns = <String, Set<String>>{
  'planning_entries': <String>{'added_event_id', 'removed_event_id'},
  'planning_close_events': <String>{'source_commit_seq'},
  'planning_close_adjustments': <String>{'source_command_id'},
};

Set<String> _ignoredColumns(String table) => <String>{
  'created_at_utc',
  'updated_at_utc',
  ...?_localOnlyColumns[table],
};

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONVERGE-PLANNER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-PLAN-002'),
    RequirementId('R-PLAN-003'),
    RequirementId('R-HOME-004'),
  ],
);

void main() {
  late PlannerHarness deviceA;
  late ForgeSchemaDatabase deviceB;
  late RemoteApplierRegistry appliersB;
  late DriftUnitOfWork unitOfWorkB;
  late String profileId;

  setUp(() async {
    deviceA = await PlannerHarness.open();
    profileId = deviceA.profileId.value;

    // Device B is a second, independent database. It is seeded with the same
    // profile and life area only — everything else must arrive by replication.
    deviceB = openSchemaDatabase();
    await insertProfile(deviceB, id: profileId);
    await insertLifeArea(deviceB, profileId, id: deviceA.lifeAreaId.value);
    unitOfWorkB = DriftUnitOfWork(
      deviceB,
      activeProfileResolver: () => profileId,
      repositoryFactories: plannerRepositoryFactories,
    );
    appliersB = RemoteApplierRegistry(
      plannerRemoteAppliers(ProfileId(profileId)),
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

  Future<List<Map<String, Object?>>> snapshot(
    ForgeSchemaDatabase db,
    String table,
  ) => tableSnapshot(
    db,
    table,
    profileId: profileId,
    orderBy: _orderBy[table]!,
    ignore: _ignoredColumns(table),
  );

  /// Asserts every replicated table is identical on both devices.
  Future<void> expectConverged() async {
    for (final String table in _orderBy.keys) {
      final String report = describeDivergence(
        table,
        await snapshot(deviceA.db, table),
        await snapshot(deviceB, table),
      );
      expect(report, isEmpty, reason: report);
    }
  }

  Future<PlanningPeriod> saveDay(String key) async {
    final Result<Object> saved = await deviceA.service.savePlanningRecord(
      commandId: deviceA.nextCommandId('save-$key'),
      profileId: deviceA.profileId,
      input: SavePlanningRecordInput(
        lifeAreaId: deviceA.lifeAreaId.value,
        kind: PlanningPeriodKind.day,
        periodKey: key,
        dailyPlanMd: SectionEdit.set('plan $key'),
      ),
    );
    expect(saved, isA<Success<Object>>(), reason: '$saved');
    return (await deviceA.reads.findByKey(
      deviceA.profileId,
      lifeAreaId: deviceA.lifeAreaId,
      kind: PlanningPeriodKind.day,
      periodKey: key,
    ))!;
  }

  // A close that exercises every classification the producer must carry, plus a
  // habit occurrence, so a mis-spelled key or a dropped item cannot pass.
  Future<void> closeDay(PlanningPeriod day, String seed) async {
    final Result<Object> closed = await deviceA.service.closePeriod(
      commandId: deviceA.nextCommandId('close-$seed'),
      profileId: deviceA.profileId,
      input: ClosePeriodInput(
        periodId: day.id.value,
        boundaryUtc: 2000000,
        metricPolicyVersion: 1,
        tasks: const <CloseTaskInput>[
          CloseTaskInput(
            taskId: 'task-done',
            isPlanned: true,
            isDue: true,
            completedAtOrBeforeBoundary: true,
            taskDueDate: '2024-06-01',
            sourceEventId: 'evt-done',
          ),
          CloseTaskInput(
            taskId: 'task-carried',
            isPlanned: true,
            isDue: false,
            completedAtOrBeforeBoundary: false,
          ),
          CloseTaskInput(
            taskId: 'task-missed',
            isPlanned: true,
            isDue: false,
            completedAtOrBeforeBoundary: false,
          ),
          CloseTaskInput(
            taskId: 'task-due-open',
            isPlanned: false,
            isDue: true,
            completedAtOrBeforeBoundary: false,
          ),
        ],
        habits: const <CloseHabitInput>[
          CloseHabitInput(occurrenceId: 'occ-1', status: 'completed'),
        ],
        carriedTaskIds: <String>{'task-carried'},
      ),
    );
    expect(closed, isA<Success<Object>>(), reason: '$closed');
  }

  group('a planning record replicates to a second device', () {
    testWithEvidence(
      _evidence('SAVE-RECORD'),
      'saving a day record converges both devices',
      () async {
        await saveDay('2024-06-01');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();
      },
    );

    testWithEvidence(
      _evidence('CLOSE-ITEMS-ARRIVE'),
      'closing a day puts every captured item on device B, not just the counts',
      () async {
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'a');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> items = await snapshot(
          deviceB,
          'planning_close_items',
        );
        // Without the producer this list was empty while
        // `planning_close_events.eligible_count` said 4, so the receiving device
        // showed a close it could not explain or open.
        expect(items, hasLength(5));
        final Map<Object?, Object?> byEntity = <Object?, Object?>{
          for (final Map<String, Object?> i in items)
            i['entity_id']: i['status'],
        };
        expect(byEntity['task-done'], 'completed');
        expect(byEntity['task-carried'], 'carried');
        expect(byEntity['task-missed'], 'missed');
        expect(byEntity['task-due-open'], 'incomplete');
        expect(byEntity['occ-1'], 'completed');
      },
    );

    testWithEvidence(
      _evidence('CLOSE-ITEM-FIELDS-SURVIVE'),
      'a replicated item keeps its planned/due flags, due date and source event',
      () async {
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'b');
        await replicateAToB();

        final Map<String, Object?> done =
            (await snapshot(deviceB, 'planning_close_items')).firstWhere(
              (Map<String, Object?> r) => r['entity_id'] == 'task-done',
            );
        // Stated as explicit values rather than only as "equals device A", so a
        // regression that dropped these on BOTH sides could not pass.
        expect(done['is_planned'], 1);
        expect(done['is_due'], 1);
        expect(done['task_due_date'], '2024-06-01');
        expect(done['source_event_id'], 'evt-done');
        expect(done['entity_type'], 'task');
      },
    );

    testWithEvidence(
      _evidence('HABIT-ITEM-KEEPS-ITS-TYPE'),
      'a habit-occurrence item is not flattened into a task item',
      () async {
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'c');
        await replicateAToB();

        final Map<String, Object?> habit = (await snapshot(
          deviceB,
          'planning_close_items',
        )).firstWhere((Map<String, Object?> r) => r['entity_id'] == 'occ-1');
        // `entity_type` is part of the primary key. Falling back to `task` would
        // file the habit's day under a task id that does not exist.
        expect(habit['entity_type'], 'habit_occurrence');
        expect(habit['is_planned'], isNull);
        expect(habit['is_due'], isNull);
      },
    );

    testWithEvidence(
      _evidence('CARRY-FORWARD'),
      'a carry-forward entry and its source both converge',
      () async {
        final PlanningPeriod source = await saveDay('2024-06-01');
        final PlanningPeriod target = await saveDay('2024-06-02');
        final Result<Object> added = await deviceA.service.addReference(
          commandId: deviceA.nextCommandId('add-ref'),
          profileId: deviceA.profileId,
          input: AddReferenceInput(
            periodId: source.id.value,
            referenceType: PlanningReferenceType.task,
            entityId: 'task-1',
          ),
        );
        expect(added, isA<Success<Object>>(), reason: '$added');
        final List<Map<String, Object?>> entries = await deviceA.rows(
          'SELECT id FROM planning_entries WHERE profile_id = ?',
          <Object?>[profileId],
        );
        final Result<Object> carried = await deviceA.service.applyCarryForward(
          commandId: deviceA.nextCommandId('carry'),
          profileId: deviceA.profileId,
          input: CarryForwardInput(
            sourcePeriodId: source.id.value,
            targetPeriodId: target.id.value,
            sourceEntryIds: <String>[entries.single['id']! as String],
          ),
        );
        expect(carried, isA<Success<Object>>(), reason: '$carried');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final List<Map<String, Object?>> onB = await tableSnapshot(
          deviceB,
          'planning_entries',
          profileId: profileId,
          orderBy: 'role, id',
        );
        expect(onB, hasLength(2));
        expect(onB.first['role'], 'carry');
        expect(onB.first['carried_from_entry_id'], onB.last['id']);
      },
    );

    testWithEvidence(
      _evidence('ADJUSTMENT-AFTER-CLOSE'),
      'an appended correction converges without rewriting the close',
      () async {
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'd');
        final Result<Object> appended = await deviceA.service
            .appendSourceCorrection(
              commandId: deviceA.nextCommandId('correct'),
              profileId: deviceA.profileId,
              input: SourceCorrectionInput(
                periodId: day.id.value,
                affectedEntityType: 'task',
                affectedEntityId: 'task-missed',
                affectedMetric: 'completed_count',
                priorClassification: 'missed',
                currentClassification: 'completed',
                delta: 1,
              ),
            );
        expect(appended, isA<Success<Object>>(), reason: '$appended');

        expect(await replicateAToB(), isEmpty);
        await expectConverged();

        final Map<String, Object?> close = (await snapshot(
          deviceB,
          'planning_close_events',
        )).single;
        // The factual close stays as it was taken; the correction is a separate
        // appended row.
        expect(close['completed_count'], 1);
        expect(
          await snapshot(deviceB, 'planning_close_adjustments'),
          hasLength(1),
        );
      },
    );

    testWithEvidence(
      _evidence('REPLAY-IDEMPOTENT'),
      'replaying the whole outbox twice leaves device B unchanged',
      () async {
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'e');

        await replicateAToB();
        final Map<String, List<Map<String, Object?>>> afterFirst =
            <String, List<Map<String, Object?>>>{
              for (final String t in _orderBy.keys)
                t: await snapshot(deviceB, t),
            };

        // A page can legitimately be re-delivered; appliers must be idempotent.
        await replicateAToB();
        for (final String t in _orderBy.keys) {
          final String report = describeDivergence(
            t,
            afterFirst[t]!,
            await snapshot(deviceB, t),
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
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'f');

        // Entity types delivered in reverse (items, then close event, then
        // period) while each type keeps its own internal order. Applied as-is
        // every child violates a foreign key, and since SQLite's OR IGNORE does
        // not cover foreign keys that would abort the whole page.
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
        final PlanningPeriod day = await saveDay('2024-06-01');
        await closeDay(day, 'g');

        // Drop the close event, keeping the items that depend on it. Throwing here
        // would leave the cursor unadvanced; the same page would be refetched and
        // split identically forever, so one orphan row would cost all future
        // replication.
        final List<RemoteChange> withoutClose =
            asRemoteChanges(await readOutboxWire(deviceA.db, profileId))
                .where(
                  (RemoteChange c) => c.entityType != 'planning_close_event',
                )
                .toList();
        late List<RemoteChange> deferred;
        await unitOfWorkB.transaction<void>((TransactionSession session) async {
          deferred = await appliersB.applyAll(session, withoutClose);
        }, origin: WriteOrigin.remoteApply);

        expect(deferred.map((RemoteChange c) => c.entityType).toSet(), <String>{
          'planning_close_item',
        });
        expect(deferred, hasLength(5));
        // The period itself still applied: unresolvable children do not hold back
        // the rest of the page.
        expect(await snapshot(deviceB, 'planning_periods'), hasLength(1));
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
