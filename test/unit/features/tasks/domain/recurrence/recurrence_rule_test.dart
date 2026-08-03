import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_end.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_frequency.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_rule.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_weekday.dart';

/// Recurrence-rule invariant tests (R-TASK-005).
///
/// **Validates: Requirements R-TASK-005**
void main() {
  final LocalDate start = LocalDate(2024, 6, 1);

  RecurrenceRule daily({int interval = 1, String tz = 'Etc/UTC'}) =>
      RecurrenceRule(
        frequency: RecurrenceFrequency.daily,
        start: start,
        timezoneId: tz,
        interval: interval,
      );

  group('construction invariants', () {
    test('an interval below one is rejected', () {
      expect(() => daily(interval: 0), throwsFormatException);
    });

    test('an empty timezone is rejected', () {
      expect(() => daily(tz: ''), throwsFormatException);
    });

    test('a BYMONTHDAY outside 1..31 is rejected', () {
      expect(
        () => RecurrenceRule(
          frequency: RecurrenceFrequency.monthly,
          start: start,
          timezoneId: 'Etc/UTC',
          byMonthDays: const <int>{32},
        ),
        throwsFormatException,
      );
    });

    test('BYDAY is rejected for monthly/yearly frequency', () {
      expect(
        () => RecurrenceRule(
          frequency: RecurrenceFrequency.monthly,
          start: start,
          timezoneId: 'Etc/UTC',
          byWeekdays: <RecurrenceWeekday>{RecurrenceWeekday.monday},
        ),
        throwsFormatException,
      );
    });

    test('BYMONTHDAY is rejected for daily/weekly frequency', () {
      expect(
        () => RecurrenceRule(
          frequency: RecurrenceFrequency.weekly,
          start: start,
          timezoneId: 'Etc/UTC',
          byMonthDays: const <int>{15},
        ),
        throwsFormatException,
      );
    });

    test('an UNTIL bound before the start date is rejected', () {
      expect(
        () => RecurrenceRule(
          frequency: RecurrenceFrequency.daily,
          start: start,
          timezoneId: 'Etc/UTC',
          end: RecurrenceEnd.until(LocalDate(2024, 5, 1)),
        ),
        throwsFormatException,
      );
    });

    test('a valid rule defaults its collections to empty and unbounded', () {
      final RecurrenceRule rule = daily();
      expect(rule.byWeekdays, isEmpty);
      expect(rule.byMonthDays, isEmpty);
      expect(rule.exceptions, isEmpty);
      expect(rule.end, RecurrenceEnd.never);
      expect(rule.interval, 1);
    });
  });

  group('isTimed', () {
    test('is false for a date-only rule', () {
      expect(daily().isTimed, isFalse);
    });

    test('is true once a time of day is set', () {
      final RecurrenceRule rule = RecurrenceRule(
        frequency: RecurrenceFrequency.daily,
        start: start,
        timezoneId: 'Etc/UTC',
        timeOfDay: LocalTime(9, 30),
      );
      expect(rule.isTimed, isTrue);
      expect(rule.timeOfDay, LocalTime(9, 30));
    });
  });

  group('withExceptions', () {
    test('returns a copy carrying the replaced exception set', () {
      final RecurrenceRule rule = daily();
      final Set<LocalDate> exceptions = <LocalDate>{
        LocalDate(2024, 6, 3),
        LocalDate(2024, 6, 5),
      };
      final RecurrenceRule updated = rule.withExceptions(exceptions);
      expect(updated.exceptions, exceptions);
      // Original stays immutable.
      expect(rule.exceptions, isEmpty);
      expect(updated.frequency, rule.frequency);
      expect(updated.start, rule.start);
      expect(updated.timezoneId, rule.timezoneId);
    });
  });
}
