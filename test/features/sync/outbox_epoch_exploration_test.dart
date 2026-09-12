/// Bug condition exploration test — outbox groups carry stale epoch.
///
/// **Property 1: Bug Condition** – Outbox Groups Carry Live Epoch
///
/// Each affected command service seeds `sync_cursors` with epoch=42 and runs a
/// representative command.  The resulting `outbox_mutations.snapshot_epoch`
/// MUST equal 42.
///
/// On UNFIXED code every assertion fails (returns 0), confirming the bug.
/// After the fix every assertion passes.
///
/// **CRITICAL**: Run this test on UNFIXED code first. Expected outcome is
/// FAILURE on unfixed code — that failure is the counterexample evidence.
///
/// **Validates: Requirements 1.1, 1.2, 1.3, 1.6**
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/after_commit_dispatcher.dart';
import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_service.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/app/infrastructure/database/deletion/trashable_entity.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/app/infrastructure/time/timezone_resolver.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/fitness/application/fitness_commands.dart';
import 'package:forge/features/fitness/infrastructure/fitness_command_service_drift.dart';
import 'package:forge/features/fitness/infrastructure/fitness_repository_factories.dart';
import 'package:forge/features/fitness/infrastructure/settings_water_tracking_store.dart';
import 'package:forge/features/focus/application/focus_commands.dart';
import 'package:forge/features/focus/infrastructure/focus_command_service_drift.dart';
import 'package:forge/features/focus/infrastructure/focus_repository_factories.dart';
import 'package:forge/features/habits/application/habit_commands.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';
import 'package:forge/features/habits/domain/habit_target.dart';
import 'package:forge/features/habits/infrastructure/habit_command_service_drift.dart';
import 'package:forge/features/habits/infrastructure/habit_repository_factories.dart';
import 'package:forge/features/learning/application/learning_commands.dart';
import 'package:forge/features/learning/domain/learning_resource_type.dart';
import 'package:forge/features/learning/infrastructure/learning_command_service_drift.dart';
import 'package:forge/features/learning/infrastructure/learning_repository_factories.dart';
import 'package:forge/features/planner/application/planner_commands.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';
import 'package:forge/features/planner/infrastructure/planner_command_service_drift.dart';
import 'package:forge/features/planner/infrastructure/planner_repository_factories.dart';
import 'package:forge/features/tasks/application/recurrence_commands.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_frequency.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_rule.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';

import '../../database/schema/schema_test_database.dart';
import '../../database/tasks/task_test_support.dart';
import '../../helpers/fake_clock.dart';
import '../../helpers/fake_id_generator.dart';

const int _seedEpoch = 42;
const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _backend = 'supabase';

/// Seeds `sync_cursors` so `currentEpoch(profileId)` returns [epoch].
Future<void> _seedEpochRow(ForgeSchemaDatabase db, {int epoch = _seedEpoch}) =>
    db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, epoch, server_seq, updated_at_utc) '
      'VALUES (?, ?, ?, 0, 0)',
      <Object?>[_profileId, _backend, epoch],
    );

/// Returns the `snapshot_epoch` values for all rows in `outbox_mutations`.
Future<List<int>> _snapshotEpochs(ForgeSchemaDatabase db) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT snapshot_epoch FROM outbox_mutations '
        'ORDER BY created_at_utc',
      )
      .get();
  return rows
      .map((QueryRow r) => r.data['snapshot_epoch'] as int)
      .toList(growable: false);
}

void main() {
  group('Bug condition exploration — outbox groups carry stale epoch '
      '(UNFIXED: all assertions fail)', () {
    // ---------------------------------------------------------------- //
    // 1. DriftFitnessCommandService — createWorkoutTemplate             //
    // ---------------------------------------------------------------- //
    test('fitness: createWorkoutTemplate stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: fitnessRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );
        final DriftFitnessCommandService service = DriftFitnessCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
          waterTracking: SettingsWaterTrackingStore(db, clock),
        );

        final Result<Object?> result = await service.createWorkoutTemplate(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          templateId: WorkoutTemplateId('tmpl-1'),
          input: const CreateWorkoutTemplateInput(
            lifeAreaId: _areaId,
            title: 'Push day',
            rank: 'm',
            exercises: <TemplateExerciseInput>[],
          ),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        // On UNFIXED code: epochs = [0] → test fails here.
        // Counterexample: DriftFitnessCommandService stamps 0,
        // expected 42.
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e — counterexample confirms bug exists',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 2. DriftFocusCommandService — start                              //
    // ---------------------------------------------------------------- //
    test('focus: start session stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final FakeMonotonicClock monotonic = FakeMonotonicClock(
          bootId: 'boot-1',
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: focusRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );
        final DriftFocusCommandService service = DriftFocusCommandService(
          bus: bus,
          clock: clock,
          monotonic: monotonic,
          idGenerator: ids,
        );

        final Result<Object?> result = await service.start(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          input: StartFocusSessionInput.countUp(lifeAreaId: _areaId),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        // Counterexample on unfixed code: stamps 0, expected 42.
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 3. DriftHabitCommandService — createHabit                        //
    // ---------------------------------------------------------------- //
    test('habits: createHabit stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: habitRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );
        final DriftHabitCommandService service = DriftHabitCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
        );

        final Result<Object?> result = await service.createHabit(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          habitId: HabitId('habit-1'),
          input: CreateHabitInput(
            lifeAreaId: _areaId,
            title: 'Morning run',
            rank: 'm',
            rule: HabitScheduleRule(
              frequency: HabitFrequency.daily,
              scheduleKind: HabitScheduleKind.dated,
              start: LocalDate(2024, 6, 1),
              timezoneId: 'UTC',
            ),
            target: HabitTarget.boolean(),
          ),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 4. DriftLearningCommandService — createResource                  //
    // ---------------------------------------------------------------- //
    test('learning: createResource stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: learningRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );
        final DriftLearningCommandService service = DriftLearningCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
        );

        final Result<Object?> result = await service.createResource(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          input: const CreateResourceInput(
            lifeAreaId: _areaId,
            title: 'Clean Code',
            type: LearningResourceType.book,
          ),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 5. DriftPlannerCommandService — savePlanningRecord               //
    // ---------------------------------------------------------------- //
    test('planner: savePlanningRecord stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: plannerRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );
        final DriftPlannerCommandService service = DriftPlannerCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
        );

        final Result<Object?> result = await service.savePlanningRecord(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          input: const SavePlanningRecordInput(
            lifeAreaId: _areaId,
            kind: PlanningPeriodKind.week,
            periodKey: '2024-W23',
          ),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 6. DriftRecurrenceCommandService — setRecurrence                 //
    // ---------------------------------------------------------------- //
    test('recurrence: setRecurrence stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);

        final FakeIdGenerator ids = FakeIdGenerator.sequential();
        final FakeClock clock = FakeClock(
          initialUtc: DateTime.utc(2024, 6, 1, 12),
        );
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
          repositoryFactories: taskRepositoryFactories,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
          afterCommit: AfterCommitDispatcher(),
        );

        // Create a task first, then seed the epoch so outbox rows from
        // task creation don't pollute the assertion.
        final DriftTaskCommandService tasks = DriftTaskCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
        );
        final Result<CommittedCommandResult> taskResult = await tasks.create(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          input: CreateTaskInput(
            lifeAreaId: LifeAreaId(_areaId),
            title: 'Daily standup',
          ),
        );
        expect(taskResult, isA<Success<CommittedCommandResult>>());
        final String taskId =
            (jsonDecode(
                      (taskResult as Success<CommittedCommandResult>)
                          .value
                          .resultPayload!,
                    )
                    as Map<String, Object?>)['id']
                as String;

        // Seed epoch AFTER task creation to isolate the recurrence rows.
        await _seedEpochRow(db);
        await db.customStatement('DELETE FROM outbox_mutations');

        final DriftRecurrenceCommandService recurrence =
            DriftRecurrenceCommandService(
              bus: bus,
              clock: clock,
              idGenerator: ids,
              timeZoneResolver: TimezonePackageResolver.initialized(),
            );
        final Result<Object?> result = await recurrence.setRecurrence(
          commandId: CommandId('cmd-2'),
          profileId: ProfileId(_profileId),
          taskId: TaskId(taskId),
          input: SetRecurrenceInput(
            rule: RecurrenceRule(
              frequency: RecurrenceFrequency.daily,
              start: LocalDate(2024, 6, 1),
              timezoneId: 'UTC',
            ),
          ),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        // Counterexample on unfixed code: stamps 0, expected 42.
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e',
          );
        }
      } finally {
        await db.close();
      }
    });

    // ---------------------------------------------------------------- //
    // 7. DeletionService — softDelete                                  //
    // ---------------------------------------------------------------- //
    test('deletion: softDelete stamps snapshot_epoch = 42 '
        '(fails on unfixed code — returns 0)', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db);

        final FakeIdGenerator ids = FakeIdGenerator.sequential(start: 1);
        final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 1, 1));
        final DriftUnitOfWork uow = DriftUnitOfWork(
          db,
          activeProfileResolver: () => _profileId,
        );
        final ForgeCommandBus bus = ForgeCommandBus(
          unitOfWork: uow,
          clock: clock,
        );
        final DeletionService deletion = DeletionService(
          bus: bus,
          registry: TrashRegistry(<TrashableEntity>[
            TrashableEntity(entityType: 'area', tableName: 'life_areas'),
          ]),
          clock: clock,
          idGenerator: ids,
          // snapshotEpoch defaults to 0 — this is the bug.
        );

        final Result<Object?> result = await deletion.softDelete(
          command: DurableCommand(
            profileId: ProfileId(_profileId),
            commandId: CommandId('cmd-del-1'),
            commandType: 'deletion',
            schemaVersion: 1,
            requestHash: 'h1',
            canonicalPayload: '{}',
          ),
          ref: const EntityRef(entityType: 'area', entityId: _areaId),
        );

        expect(result, isA<Success<Object?>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        // On UNFIXED code: epochs = [0] → test fails here.
        // Counterexample: DeletionService uses constructor field (0),
        // not the live epoch (42).
        for (final int e in epochs) {
          expect(
            e,
            _seedEpoch,
            reason:
                'snapshot_epoch should match live epoch $_seedEpoch '
                'but was $e — DeletionService still uses stale '
                'constructor field',
          );
        }
      } finally {
        await db.close();
      }
    });
  });
}
