/// The two commands that make a workout plan usable (R-FIT-001, R-FIT-002).
///
/// Before these, a template was fixed at creation and a session could never gain a
/// set, so a plan could be named and then never used. The tests below concentrate
/// on the refusals, because both commands attach a child to a parent and the
/// dangerous outcomes are all "attached to the wrong thing" or "attached to
/// nothing".
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/fitness/application/fitness_commands.dart';
import 'package:forge/features/fitness/domain/body_measurement.dart';
import 'package:forge/features/fitness/domain/workout_session.dart';
import 'package:forge/features/fitness/domain/workout_template.dart';

import 'fitness_test_support.dart';

void main() {
  late FitnessHarness harness;

  setUp(() async {
    harness = await FitnessHarness.open();
  });

  tearDown(() async {
    await harness.close();
  });

  Future<void> makeTemplate({String id = 'tmpl-1'}) async {
    final Result<Object> created = await harness.service.createWorkoutTemplate(
      commandId: harness.nextCommandId('tmpl-$id'),
      profileId: harness.profileId,
      templateId: WorkoutTemplateId(id),
      input: const CreateWorkoutTemplateInput(
        lifeAreaId: 'area-1',
        title: 'Gym Day',
        rank: 'm',
      ),
    );
    expect(created, isA<Success<Object>>());
  }

  Future<String> makeSessionWithExercise({String id = 'sess-1'}) async {
    final Result<Object> logged = await harness.service.logWorkoutSession(
      commandId: harness.nextCommandId('sess-$id'),
      profileId: harness.profileId,
      sessionId: WorkoutSessionId(id),
      input: LogWorkoutSessionInput(
        lifeAreaId: 'area-1',
        title: 'Gym Day',
        startedAtUtc: harness.clock.utcNow().millisecondsSinceEpoch,
        exercises: const <ExerciseLogInput>[
          ExerciseLogInput(name: 'Bench press', rank: 'a'),
        ],
      ),
    );
    expect(logged, isA<Success<Object>>());
    final List<ExerciseLog> logs = await harness.queries.sessionExercises(
      harness.profileId.value,
      id,
    );
    return logs.single.id.value;
  }

  group('addTemplateExercise (R-FIT-001)', () {
    test('appends an exercise to an existing plan', () async {
      await makeTemplate();

      final Result<Object> result = await harness.service.addTemplateExercise(
        commandId: harness.nextCommandId('add-1'),
        profileId: harness.profileId,
        templateId: WorkoutTemplateId('tmpl-1'),
        input: const AddTemplateExerciseInput(
          name: 'Squat',
          targetSets: 3,
          targetReps: 10,
        ),
      );

      expect(result, isA<Success<Object>>());
      final List<TemplateExercise> exercises = await harness.queries
          .templateExercises(harness.profileId.value, 'tmpl-1');
      expect(exercises.single.name, 'Squat');
      expect(exercises.single.targetSets, 3);
      expect(exercises.single.targetReps, 10);
    });

    test('keeps the order exercises were added in', () async {
      // A plan is a sequence — chest before triceps is a decision, not a
      // coincidence — so appends must not reshuffle.
      await makeTemplate();
      for (final String name in <String>['Bench', 'Squat', 'Row']) {
        await harness.service.addTemplateExercise(
          commandId: harness.nextCommandId('add-$name'),
          profileId: harness.profileId,
          templateId: WorkoutTemplateId('tmpl-1'),
          input: AddTemplateExerciseInput(name: name),
        );
      }

      final List<TemplateExercise> exercises = await harness.queries
          .templateExercises(harness.profileId.value, 'tmpl-1');
      expect(exercises.map((TemplateExercise e) => e.name).toList(), <String>[
        'Bench',
        'Squat',
        'Row',
      ]);
    });

    test('a missing target is stored as absent, not as zero', () async {
      // "No prescribed count" and "a prescribed count of none" are different
      // statements; rendering the second would tell the user to do zero sets.
      await makeTemplate();
      await harness.service.addTemplateExercise(
        commandId: harness.nextCommandId('add-plain'),
        profileId: harness.profileId,
        templateId: WorkoutTemplateId('tmpl-1'),
        input: const AddTemplateExerciseInput(name: 'Plank'),
      );

      final List<TemplateExercise> exercises = await harness.queries
          .templateExercises(harness.profileId.value, 'tmpl-1');
      expect(exercises.single.targetSets, isNull);
      expect(exercises.single.targetReps, isNull);
    });

    test('refuses a blank name and writes nothing', () async {
      await makeTemplate();

      final Result<Object> result = await harness.service.addTemplateExercise(
        commandId: harness.nextCommandId('add-blank'),
        profileId: harness.profileId,
        templateId: WorkoutTemplateId('tmpl-1'),
        input: const AddTemplateExerciseInput(name: '   '),
      );

      expect(result, isA<Failed<Object>>());
      expect(
        await harness.scalar('SELECT COUNT(*) FROM template_exercises'),
        0,
      );
    });

    test('refuses an unknown template rather than orphaning a child', () async {
      // An exercise whose plan does not exist is unreachable by any surface and
      // would still replicate to every other device.
      final Result<Object> result = await harness.service.addTemplateExercise(
        commandId: harness.nextCommandId('add-orphan'),
        profileId: harness.profileId,
        templateId: WorkoutTemplateId('nope'),
        input: const AddTemplateExerciseInput(name: 'Squat'),
      );

      expect(result, isA<Failed<Object>>());
      expect(
        await harness.scalar('SELECT COUNT(*) FROM template_exercises'),
        0,
      );
    });

    test('enqueues the child for replication', () async {
      // The plan has to reach the user's other devices; a local-only exercise
      // would make the same template show different contents per device.
      await makeTemplate();
      final int before = await harness.scalar(
        "SELECT COUNT(*) FROM outbox_mutations "
        "WHERE entity_type = 'template_exercise'",
      );

      await harness.service.addTemplateExercise(
        commandId: harness.nextCommandId('add-sync'),
        profileId: harness.profileId,
        templateId: WorkoutTemplateId('tmpl-1'),
        input: const AddTemplateExerciseInput(name: 'Deadlift'),
      );

      expect(
        await harness.scalar(
          "SELECT COUNT(*) FROM outbox_mutations "
          "WHERE entity_type = 'template_exercise'",
        ),
        before + 1,
      );
    });
  });

  group('logSet (R-FIT-001, R-FIT-002)', () {
    test('records reps and weight against an exercise', () async {
      final String exerciseId = await makeSessionWithExercise();

      final Result<Object> result = await harness.service.logSet(
        commandId: harness.nextCommandId('set-1'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('sess-1'),
        input: LogSetInput(
          exerciseLogId: exerciseId,
          reps: 8,
          weightValue: 60,
          weightUnit: 'kg',
        ),
      );

      expect(result, isA<Success<Object>>());
      final List<SetLog> sets = await harness.queries.exerciseSets(
        harness.profileId.value,
        exerciseId,
      );
      expect(sets.single.reps, 8);
      expect(sets.single.weight?.enteredUnit, 'kg');
    });

    test('accepts reps with no weight', () async {
      // Pull-ups and press-ups have a count and no load; demanding a number would
      // mean the user inventing one.
      final String exerciseId = await makeSessionWithExercise();

      final Result<Object> result = await harness.service.logSet(
        commandId: harness.nextCommandId('set-bodyweight'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('sess-1'),
        input: LogSetInput(exerciseLogId: exerciseId, reps: 12),
      );

      expect(result, isA<Success<Object>>());
      final List<SetLog> sets = await harness.queries.exerciseSets(
        harness.profileId.value,
        exerciseId,
      );
      expect(sets.single.reps, 12);
      expect(sets.single.weight, isNull);
    });

    test('refuses a set that records neither reps nor weight', () async {
      final String exerciseId = await makeSessionWithExercise();

      final Result<Object> result = await harness.service.logSet(
        commandId: harness.nextCommandId('set-empty'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('sess-1'),
        input: LogSetInput(exerciseLogId: exerciseId),
      );

      expect(result, isA<Failed<Object>>());
      expect(await harness.scalar('SELECT COUNT(*) FROM set_logs'), 0);
    });

    test('refuses an exercise that belongs to another session', () async {
      // The important refusal. Without the parent check, passing another
      // workout's exercise id would file today's set into last week's history.
      final String otherExercise = await makeSessionWithExercise(id: 'sess-1');
      await makeSessionWithExercise(id: 'sess-2');

      final Result<Object> result = await harness.service.logSet(
        commandId: harness.nextCommandId('set-cross'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('sess-2'),
        input: LogSetInput(exerciseLogId: otherExercise, reps: 5),
      );

      expect(result, isA<Failed<Object>>());
      expect(await harness.scalar('SELECT COUNT(*) FROM set_logs'), 0);
    });

    test('refuses an unknown session', () async {
      final String exerciseId = await makeSessionWithExercise();

      final Result<Object> result = await harness.service.logSet(
        commandId: harness.nextCommandId('set-nosession'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('nope'),
        input: LogSetInput(exerciseLogId: exerciseId, reps: 5),
      );

      expect(result, isA<Failed<Object>>());
      expect(await harness.scalar('SELECT COUNT(*) FROM set_logs'), 0);
    });

    test('keeps sets in the order they were performed', () async {
      final String exerciseId = await makeSessionWithExercise();
      for (final int reps in <int>[10, 8, 6]) {
        await harness.service.logSet(
          commandId: harness.nextCommandId('set-seq-$reps'),
          profileId: harness.profileId,
          sessionId: WorkoutSessionId('sess-1'),
          input: LogSetInput(exerciseLogId: exerciseId, reps: reps),
        );
      }

      final List<SetLog> sets = await harness.queries.exerciseSets(
        harness.profileId.value,
        exerciseId,
      );
      expect(sets.map((SetLog s) => s.reps).toList(), <int>[10, 8, 6]);
    });

    test('enqueues the set for replication', () async {
      final String exerciseId = await makeSessionWithExercise();
      final int before = await harness.scalar(
        "SELECT COUNT(*) FROM outbox_mutations WHERE entity_type = 'set_log'",
      );

      await harness.service.logSet(
        commandId: harness.nextCommandId('set-sync'),
        profileId: harness.profileId,
        sessionId: WorkoutSessionId('sess-1'),
        input: LogSetInput(exerciseLogId: exerciseId, reps: 5),
      );

      expect(
        await harness.scalar(
          "SELECT COUNT(*) FROM outbox_mutations WHERE entity_type = 'set_log'",
        ),
        before + 1,
      );
    });
  });

  group('body weight keeps its date (R-FIT-002)', () {
    test('a backdated weigh-in is stored on the day given', () async {
      // The reason the date exists: catching up on a day you forgot is the normal
      // case, and stamping it "now" would put every entry on the day you noticed.
      final DateTime yesterday = DateTime.utc(2026, 8, 10, 12);

      final Result<Object> result = await harness.service.recordBodyMeasurement(
        commandId: harness.nextCommandId('bw-1'),
        profileId: harness.profileId,
        measurementId: BodyMeasurementId('bw-1'),
        input: RecordBodyMeasurementInput(
          lifeAreaId: 'area-1',
          value: 74.5,
          unit: 'kg',
          measuredAtUtc: yesterday.millisecondsSinceEpoch,
        ),
      );

      expect(result, isA<Success<Object>>());
      final List<BodyMeasurement> history = await harness.queries
          .bodyMeasurementHistory(
            harness.profileId.value,
            fromUtc: DateTime.utc(2026).millisecondsSinceEpoch,
            toUtc: DateTime.utc(2027).millisecondsSinceEpoch,
          );
      expect(history.single.measuredAtUtc, yesterday.millisecondsSinceEpoch);
      expect(history.single.value.enteredUnit, 'kg');
    });
  });
}
