import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/domain/workout_template.dart';

/// A [WorkoutTemplate] is a pure value object (R-FIT-001): its status enum
/// parses from wire, and [WorkoutTemplate.copyWith] copies every field with
/// explicit clear semantics.
void main() {
  WorkoutTemplate template() => WorkoutTemplate(
    id: WorkoutTemplateId('tmpl-1'),
    lifeAreaId: LifeAreaId('area-1'),
    title: 'Push Day',
    rank: 'n',
    status: WorkoutTemplateStatus.active,
    revision: 1,
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    noteId: 'note-1',
    deletedAtUtc: 2000,
  );

  group('WorkoutTemplateStatus.fromWire', () {
    test('maps every known wire value', () {
      expect(
        WorkoutTemplateStatus.fromWire('active'),
        WorkoutTemplateStatus.active,
      );
      expect(
        WorkoutTemplateStatus.fromWire('archived'),
        WorkoutTemplateStatus.archived,
      );
    });

    test('rejects an unknown wire value', () {
      expect(
        () => WorkoutTemplateStatus.fromWire('paused'),
        throwsFormatException,
      );
    });
  });

  group('WorkoutTemplate', () {
    test('isDeleted reflects the tombstone', () {
      expect(template().isDeleted, isTrue);
      final WorkoutTemplate live = template().copyWith(clearDeletedAt: true);
      expect(live.isDeleted, isFalse);
    });

    test('copyWith with no arguments preserves every field', () {
      final WorkoutTemplate original = template();
      final WorkoutTemplate copy = original.copyWith();
      expect(copy.id, original.id);
      expect(copy.lifeAreaId, original.lifeAreaId);
      expect(copy.title, original.title);
      expect(copy.rank, original.rank);
      expect(copy.status, original.status);
      expect(copy.noteId, original.noteId);
      expect(copy.revision, original.revision);
      expect(copy.createdAtUtc, original.createdAtUtc);
      expect(copy.updatedAtUtc, original.updatedAtUtc);
      expect(copy.deletedAtUtc, original.deletedAtUtc);
    });

    test('copyWith overrides the provided fields', () {
      final WorkoutTemplate copy = template().copyWith(
        title: 'Pull Day',
        rank: 'p',
        status: WorkoutTemplateStatus.archived,
        noteId: 'note-2',
        revision: 2,
        updatedAtUtc: 3000,
        deletedAtUtc: 4000,
      );
      expect(copy.title, 'Pull Day');
      expect(copy.rank, 'p');
      expect(copy.status, WorkoutTemplateStatus.archived);
      expect(copy.noteId, 'note-2');
      expect(copy.revision, 2);
      expect(copy.updatedAtUtc, 3000);
      expect(copy.deletedAtUtc, 4000);
    });

    test('copyWith clearNoteId nulls the note reference', () {
      final WorkoutTemplate copy = template().copyWith(clearNoteId: true);
      expect(copy.noteId, isNull);
    });
  });

  group('TemplateExercise', () {
    test('stores its planned prescription verbatim', () {
      final TemplateExercise exercise = TemplateExercise(
        id: TemplateExerciseId('ex-1'),
        templateId: WorkoutTemplateId('tmpl-1'),
        name: 'Bench Press',
        rank: 'n',
        targetSets: 3,
        targetReps: 5,
        notes: 'warm up first',
      );
      expect(exercise.name, 'Bench Press');
      expect(exercise.targetSets, 3);
      expect(exercise.targetReps, 5);
      expect(exercise.notes, 'warm up first');
    });
  });
}
