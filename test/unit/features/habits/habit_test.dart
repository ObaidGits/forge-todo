import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/habits/domain/habit.dart';

/// Habit aggregate status decoding, flags, and copyWith semantics
/// (R-HABIT-001, R-GEN-002).
void main() {
  Habit habit() => Habit(
    id: HabitId('habit-1'),
    lifeAreaId: LifeAreaId('area-1'),
    title: 'Meditate',
    currentScheduleVersionId: 'v-1',
    rank: 'n',
    status: HabitStatus.active,
    revision: 1,
    createdAtUtc: 100,
    updatedAtUtc: 200,
  );

  test('HabitStatus wire round-trips and rejects unknown values', () {
    for (final HabitStatus status in HabitStatus.values) {
      expect(HabitStatus.fromWire(status.wire), status);
    }
    expect(() => HabitStatus.fromWire('paused'), throwsFormatException);
  });

  test('paused and deleted flags reflect their instants', () {
    expect(habit().isPaused, isFalse);
    expect(habit().isDeleted, isFalse);
    final Habit changed = habit().copyWith(pausedAtUtc: 5, deletedAtUtc: 6);
    expect(changed.isPaused, isTrue);
    expect(changed.isDeleted, isTrue);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final Habit base = habit();
      final Habit updated = base.copyWith(
        title: 'Journal',
        currentScheduleVersionId: 'v-2',
        rank: 'z',
        status: HabitStatus.archived,
        revision: 2,
        updatedAtUtc: 999,
      );
      expect(updated.title, 'Journal');
      expect(updated.currentScheduleVersionId, 'v-2');
      expect(updated.rank, 'z');
      expect(updated.status, HabitStatus.archived);
      expect(updated.revision, 2);
      expect(updated.updatedAtUtc, 999);
      expect(updated.id, base.id);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('sets and clears the paused instant', () {
      final Habit paused = habit().copyWith(pausedAtUtc: 42);
      expect(paused.pausedAtUtc, 42);
      final Habit resumed = paused.copyWith(clearPausedAt: true);
      expect(resumed.pausedAtUtc, isNull);
    });

    test('sets and clears the deleted instant', () {
      final Habit deleted = habit().copyWith(deletedAtUtc: 42);
      expect(deleted.deletedAtUtc, 42);
      final Habit restored = deleted.copyWith(clearDeletedAt: true);
      expect(restored.deletedAtUtc, isNull);
    });
  });
}
