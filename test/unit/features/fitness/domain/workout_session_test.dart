import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/domain/measured_quantity.dart';
import 'package:forge/features/fitness/domain/workout_session.dart';

/// A [WorkoutSession] is a pure value object (R-FIT-001): [WorkoutSession.copyWith]
/// copies every field and honours the explicit clear flags.
void main() {
  WorkoutSession session() => WorkoutSession(
    id: WorkoutSessionId('sess-1'),
    lifeAreaId: LifeAreaId('area-1'),
    title: 'Morning Lift',
    startedAtUtc: 1000,
    revision: 1,
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    templateId: WorkoutTemplateId('tmpl-1'),
    endedAtUtc: 5000,
    durationSec: 3600,
    noteId: 'note-1',
    deletedAtUtc: 6000,
  );

  test('isDeleted reflects the tombstone', () {
    expect(session().isDeleted, isTrue);
    expect(session().copyWith(clearDeletedAt: true).isDeleted, isFalse);
  });

  test('copyWith with no arguments preserves every field', () {
    final WorkoutSession original = session();
    final WorkoutSession copy = original.copyWith();
    expect(copy.id, original.id);
    expect(copy.lifeAreaId, original.lifeAreaId);
    expect(copy.title, original.title);
    expect(copy.templateId, original.templateId);
    expect(copy.startedAtUtc, original.startedAtUtc);
    expect(copy.endedAtUtc, original.endedAtUtc);
    expect(copy.durationSec, original.durationSec);
    expect(copy.noteId, original.noteId);
    expect(copy.revision, original.revision);
    expect(copy.createdAtUtc, original.createdAtUtc);
    expect(copy.updatedAtUtc, original.updatedAtUtc);
    expect(copy.deletedAtUtc, original.deletedAtUtc);
  });

  test('copyWith overrides the provided fields', () {
    final WorkoutSession copy = session().copyWith(
      title: 'Evening Lift',
      endedAtUtc: 7000,
      durationSec: 4200,
      noteId: 'note-2',
      revision: 3,
      updatedAtUtc: 8000,
      deletedAtUtc: 9000,
    );
    expect(copy.title, 'Evening Lift');
    expect(copy.endedAtUtc, 7000);
    expect(copy.durationSec, 4200);
    expect(copy.noteId, 'note-2');
    expect(copy.revision, 3);
    expect(copy.updatedAtUtc, 8000);
    expect(copy.deletedAtUtc, 9000);
  });

  test('copyWith clear flags null the optional fields', () {
    final WorkoutSession copy = session().copyWith(
      clearEndedAt: true,
      clearDuration: true,
      clearNoteId: true,
    );
    expect(copy.endedAtUtc, isNull);
    expect(copy.durationSec, isNull);
    expect(copy.noteId, isNull);
  });

  test('ExerciseLog stores its performed name and rank', () {
    final ExerciseLog log = ExerciseLog(
      id: ExerciseLogId('ex-1'),
      workoutId: WorkoutSessionId('sess-1'),
      name: 'Squat',
      rank: 'n',
      notes: 'felt strong',
    );
    expect(log.name, 'Squat');
    expect(log.rank, 'n');
    expect(log.notes, 'felt strong');
  });

  test('SetLog carries optional measured quantities', () {
    final SetLog set = SetLog(
      id: SetLogId('set-1'),
      exerciseLogId: ExerciseLogId('ex-1'),
      rank: 'n',
      reps: 5,
      weight: MeasuredQuantity.of(135, 'lb'),
      durationSec: 30,
      distance: MeasuredQuantity.of(100, 'm'),
      completedAtUtc: 4000,
    );
    expect(set.reps, 5);
    expect(set.weight!.enteredUnit, 'lb');
    expect(set.durationSec, 30);
    expect(set.distance!.enteredUnit, 'm');
    expect(set.completedAtUtc, 4000);
  });
}
