/// Preservation property tests — outbox snapshotEpoch on epoch-0 devices.
///
/// **Property 3: Preservation** – Epoch-0 Devices and Valid Rows Unchanged
///
/// Preservation cases (must PASS on unfixed code):
///  - Each affected service with no `sync_cursors` row stamps
///    `snapshot_epoch = 0`.
///  - `DriftTaskCommandService` seeded at epoch=99 stamps 99 (already correct).
///  - `DriftNoteCommandService` seeded at epoch=99 stamps 99 (already correct).
///
/// Fix-check cases (will FAIL on unfixed code — marked skip until fix lands):
///  - Each affected service seeded at epoch=7 must stamp 7.
///
/// **Validates: Requirements 3.1, 3.2, 3.3, 3.4, 3.5, 3.6, 3.7**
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
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/notes/infrastructure/note_command_service_drift.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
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

const String _profileId = 'profile-1';
const String _areaId = 'area-1';
const String _backend = 'supabase';

/// Seeds a `sync_cursors` row so `currentEpoch(profileId)` returns [epoch].
Future<void> _seedEpochRow(ForgeSchemaDatabase db, {required int epoch}) =>
    db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, epoch, server_seq, updated_at_utc) '
      'VALUES (?, ?, ?, 0, 0)',
      <Object?>[_profileId, _backend, epoch],
    );

/// Returns all `snapshot_epoch` values in `outbox_mutations`, oldest first.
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

// ---------------------------------------------------------------------------
// Shared command runners — each returns the list of snapshot_epoch values
// written to outbox_mutations after the command runs.
// ---------------------------------------------------------------------------

Future<List<int>> _runFitness(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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
  return _snapshotEpochs(db);
}

Future<List<int>> _runFocus(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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
    monotonic: FakeMonotonicClock(bootId: 'boot-1'),
    idGenerator: ids,
  );
  final Result<Object?> result = await service.start(
    commandId: CommandId('cmd-1'),
    profileId: ProfileId(_profileId),
    input: StartFocusSessionInput.countUp(lifeAreaId: _areaId),
  );
  expect(result, isA<Success<Object?>>());
  return _snapshotEpochs(db);
}

Future<List<int>> _runHabits(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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
  return _snapshotEpochs(db);
}

Future<List<int>> _runLearning(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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
  return _snapshotEpochs(db);
}

Future<List<int>> _runPlanner(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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
  return _snapshotEpochs(db);
}

/// Runs recurrence: creates a task first, seeds epoch AFTER, then sets a
/// recurrence rule and returns the snapshot_epoch values for recurrence rows.
Future<List<int>> _runRecurrence(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  final FakeIdGenerator ids = FakeIdGenerator.sequential();
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 1, 12));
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

  // Seed epoch AFTER task creation; clear outbox rows from task creation.
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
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
  return _snapshotEpochs(db);
}

Future<List<int>> _runDeletion(
  ForgeSchemaDatabase db, {
  required bool withEpochRow,
  int epoch = 0,
}) async {
  if (withEpochRow) {
    await _seedEpochRow(db, epoch: epoch);
  }
  final FakeIdGenerator ids = FakeIdGenerator.sequential(start: 1);
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2024, 1, 1));
  final DriftUnitOfWork uow = DriftUnitOfWork(
    db,
    activeProfileResolver: () => _profileId,
  );
  final ForgeCommandBus bus = ForgeCommandBus(unitOfWork: uow, clock: clock);
  final DeletionService deletion = DeletionService(
    bus: bus,
    registry: TrashRegistry(<TrashableEntity>[
      TrashableEntity(entityType: 'area', tableName: 'life_areas'),
    ]),
    clock: clock,
    idGenerator: ids,
    // snapshotEpoch defaults to 0 — preservation case proves COALESCE=0.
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
  return _snapshotEpochs(db);
}

void main() {
  // =========================================================================
  // PRESERVATION — epoch-0 devices stamp snapshotEpoch = 0
  // =========================================================================
  group('Preservation — epoch-0 devices stamp snapshotEpoch = 0', () {
    // No sync_cursors row: COALESCE(MAX(epoch), 0) = 0 on both fixed and
    // unfixed code.  These MUST pass before the fix lands.

    test('fitness: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runFitness(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });

    test('focus: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runFocus(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });

    test('habits: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runHabits(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });
  });

  group('Preservation — epoch-0 devices stamp snapshotEpoch = 0 (cont.)', () {
    test('learning: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runLearning(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });

    test('planner: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runPlanner(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });

    test('recurrence: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runRecurrence(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 0, reason: 'epoch-0 device must stamp 0');
        }
      } finally {
        await db.close();
      }
    });

    test('deletion: no sync_cursors row → snapshot_epoch = 0', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runDeletion(db, withEpochRow: false);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            0,
            reason:
                'COALESCE(MAX(epoch), 0) = 0 when no sync_cursors row; '
                'must preserve existing epoch-0 behavior',
          );
        }
      } finally {
        await db.close();
      }
    });
  });

  group('Preservation — already-correct services unchanged at epoch=99', () {
    // DriftTaskCommandService and DriftNoteCommandService already call
    // currentEpoch(). These tests confirm the pattern produces correct results
    // and must pass on both fixed and unfixed code.

    test('task: epoch=99 in sync_cursors → snapshot_epoch = 99', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        await _seedEpochRow(db, epoch: 99);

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
        final DriftTaskCommandService service = DriftTaskCommandService(
          bus: bus,
          clock: clock,
          idGenerator: ids,
        );
        final Result<CommittedCommandResult> result = await service.create(
          commandId: CommandId('cmd-1'),
          profileId: ProfileId(_profileId),
          input: CreateTaskInput(
            lifeAreaId: LifeAreaId(_areaId),
            title: 'Preserved task',
          ),
        );
        expect(result, isA<Success<CommittedCommandResult>>());
        final List<int> epochs = await _snapshotEpochs(db);
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            99,
            reason: 'DriftTaskCommandService already correct — must stamp 99',
          );
        }
      } finally {
        await db.close();
      }
    });
  });

  group(
    'Preservation — already-correct services unchanged at epoch=99 (notes)',
    () {
      test('note: epoch=99 in sync_cursors → snapshot_epoch = 99', () async {
        final ForgeSchemaDatabase db = openSchemaDatabase();
        try {
          await insertProfile(db);
          await insertLifeArea(db, _profileId, id: _areaId);
          await _seedEpochRow(db, epoch: 99);

          final FakeIdGenerator ids = FakeIdGenerator.sequential();
          final FakeClock clock = FakeClock(
            initialUtc: DateTime.utc(2024, 6, 1, 12),
          );
          final DriftUnitOfWork uow = DriftUnitOfWork(
            db,
            activeProfileResolver: () => _profileId,
            repositoryFactories: noteRepositoryFactories,
          );
          final ForgeCommandBus bus = ForgeCommandBus(
            unitOfWork: uow,
            clock: clock,
            afterCommit: AfterCommitDispatcher(),
          );
          final DriftNoteCommandService service = DriftNoteCommandService(
            bus: bus,
            clock: clock,
            idGenerator: ids,
          );
          final Result<CommittedCommandResult> result = await service.create(
            commandId: CommandId('cmd-1'),
            profileId: ProfileId(_profileId),
            input: CreateNoteInput(
              lifeAreaId: LifeAreaId(_areaId),
              title: 'Preserved note',
            ),
          );
          expect(result, isA<Success<CommittedCommandResult>>());
          final List<int> epochs = await _snapshotEpochs(db);
          expect(epochs, isNotEmpty);
          for (final int e in epochs) {
            expect(
              e,
              99,
              reason: 'DriftNoteCommandService already correct — must stamp 99',
            );
          }
        } finally {
          await db.close();
        }
      });
    },
  );

  // =========================================================================
  // FIX CHECK — epoch-N devices must stamp snapshotEpoch = N
  // These fail on unfixed code. Marked skip until tasks 5/6 complete.
  // =========================================================================
  group('Fix check — epoch-N devices stamp snapshotEpoch = N', () {
    test('fitness: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runFitness(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });

    test('focus: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runFocus(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });
  });

  group('Fix check — epoch-N devices stamp snapshotEpoch = N (cont.)', () {
    test('habits: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runHabits(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });

    test('learning: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runLearning(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });

    test('planner: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runPlanner(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });
  });

  group('Fix check — epoch-N devices stamp snapshotEpoch = N '
      '(recurrence + deletion)', () {
    test('recurrence: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runRecurrence(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(e, 7, reason: 'fixed service must stamp live epoch 7');
        }
      } finally {
        await db.close();
      }
    });

    test('deletion: epoch=7 in sync_cursors → snapshot_epoch = 7', () async {
      final ForgeSchemaDatabase db = openSchemaDatabase();
      try {
        await insertProfile(db);
        await insertLifeArea(db, _profileId, id: _areaId);
        final List<int> epochs = await _runDeletion(
          db,
          withEpochRow: true,
          epoch: 7,
        );
        expect(epochs, isNotEmpty);
        for (final int e in epochs) {
          expect(
            e,
            7,
            reason: 'fixed DeletionService must read live epoch 7 from body',
          );
        }
      } finally {
        await db.close();
      }
    });
  });
}
