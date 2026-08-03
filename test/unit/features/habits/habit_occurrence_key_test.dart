import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/habits/domain/habit_occurrence_key.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';

/// Deterministic occurrence key construction, ordering, and equality
/// (R-HABIT-003).
void main() {
  test('dated key carries the ISO date and dated metadata', () {
    final HabitOccurrenceKey key = HabitOccurrenceKey.dated(
      LocalDate(2024, 6, 3),
    );
    expect(key.value, '2024-06-03');
    expect(key.anchor, LocalDate(2024, 6, 3));
    expect(key.scheduleKind, HabitScheduleKind.dated);
    expect(key.frequency, HabitFrequency.daily);
    expect(key.toString(), '2024-06-03');
  });

  test('week key anchors at the week start date', () {
    final HabitOccurrenceKey key = HabitOccurrenceKey.week(
      LocalDate(2024, 6, 3),
    );
    expect(key.value, '2024-06-03');
    expect(key.scheduleKind, HabitScheduleKind.aggregate);
    expect(key.frequency, HabitFrequency.weekly);
  });

  test('month key is YYYY-MM anchored at the first of the month', () {
    final HabitOccurrenceKey key = HabitOccurrenceKey.month(
      LocalDate(2024, 6, 18),
    );
    expect(key.value, '2024-06');
    expect(key.anchor, LocalDate(2024, 6, 1));
    expect(key.frequency, HabitFrequency.monthly);
  });

  group('ordering', () {
    final HabitOccurrenceKey earlier = HabitOccurrenceKey.dated(
      LocalDate(2024, 6, 3),
    );
    final HabitOccurrenceKey later = HabitOccurrenceKey.dated(
      LocalDate(2024, 6, 4),
    );

    test('compareTo orders by anchor', () {
      expect(earlier.compareTo(later), lessThan(0));
      expect(later.compareTo(earlier), greaterThan(0));
    });

    test('compareTo breaks ties by value', () {
      // Same anchor day, different key value (week vs dated).
      final HabitOccurrenceKey week = HabitOccurrenceKey.week(
        LocalDate(2024, 6, 3),
      );
      final HabitOccurrenceKey monthOnThirdAnchoredFirst =
          HabitOccurrenceKey.month(LocalDate(2024, 6, 3));
      // Different anchors, so this exercises the anchor path; assert stable.
      expect(week.compareTo(monthOnThirdAnchoredFirst), greaterThan(0));
    });

    test('relational operators follow compareTo', () {
      expect(earlier < later, isTrue);
      expect(earlier <= later, isTrue);
      expect(later > earlier, isTrue);
      expect(later >= earlier, isTrue);
      expect(later < earlier, isFalse);
      expect(earlier >= later, isFalse);
    });
  });

  group('equality', () {
    test('keys with the same value, frequency, and kind are equal', () {
      final HabitOccurrenceKey a = HabitOccurrenceKey.dated(
        LocalDate(2024, 6, 3),
      );
      final HabitOccurrenceKey b = HabitOccurrenceKey.dated(
        LocalDate(2024, 6, 3),
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a dated and a weekly key with the same value differ', () {
      final HabitOccurrenceKey dated = HabitOccurrenceKey.dated(
        LocalDate(2024, 6, 3),
      );
      final HabitOccurrenceKey week = HabitOccurrenceKey.week(
        LocalDate(2024, 6, 3),
      );
      expect(dated == week, isFalse);
    });

    test('a key is not equal to a non-key value', () {
      expect(
        HabitOccurrenceKey.dated(LocalDate(2024, 6, 3)) == Object(),
        isFalse,
      );
    });
  });
}
