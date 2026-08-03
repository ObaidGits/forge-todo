import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';

/// Cadence enum decoding and schedule-rule invariant validation
/// (R-HABIT-001, R-HABIT-003).
void main() {
  group('enum wire decoding', () {
    test('HabitFrequency round-trips and rejects unknown values', () {
      for (final HabitFrequency freq in HabitFrequency.values) {
        expect(HabitFrequency.fromWire(freq.wire), freq);
      }
      expect(() => HabitFrequency.fromWire('yearly'), throwsFormatException);
    });

    test('HabitScheduleKind round-trips and rejects unknown values', () {
      for (final HabitScheduleKind kind in HabitScheduleKind.values) {
        expect(HabitScheduleKind.fromWire(kind.wire), kind);
      }
      expect(
        () => HabitScheduleKind.fromWire('rolling'),
        throwsFormatException,
      );
    });
  });

  group('HabitScheduleRule validation', () {
    test('rejects an interval below 1', () {
      expect(
        () => HabitScheduleRule(
          frequency: HabitFrequency.daily,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 1, 1),
          timezoneId: 'Etc/UTC',
          interval: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects an empty timezone', () {
      expect(
        () => HabitScheduleRule(
          frequency: HabitFrequency.daily,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 1, 1),
          timezoneId: '',
        ),
        throwsFormatException,
      );
    });

    test('rejects a week start outside 1..7', () {
      expect(
        () => HabitScheduleRule(
          frequency: HabitFrequency.daily,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 1, 1),
          timezoneId: 'Etc/UTC',
          weekStart: 8,
        ),
        throwsFormatException,
      );
    });

    test('rejects a weekday outside 1..7', () {
      expect(
        () => HabitScheduleRule(
          frequency: HabitFrequency.weekly,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 1, 1),
          timezoneId: 'Etc/UTC',
          weekdays: <int>{9},
        ),
        throwsFormatException,
      );
    });

    test('rejects a month day outside 1..31', () {
      expect(
        () => HabitScheduleRule(
          frequency: HabitFrequency.monthly,
          scheduleKind: HabitScheduleKind.dated,
          start: LocalDate(2024, 1, 1),
          timezoneId: 'Etc/UTC',
          monthDays: <int>{40},
        ),
        throwsFormatException,
      );
    });

    test('isAggregate reflects the schedule kind', () {
      final HabitScheduleRule aggregate = HabitScheduleRule(
        frequency: HabitFrequency.weekly,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      expect(aggregate.isAggregate, isTrue);

      final HabitScheduleRule dated = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      expect(dated.isAggregate, isFalse);
    });
  });
}
