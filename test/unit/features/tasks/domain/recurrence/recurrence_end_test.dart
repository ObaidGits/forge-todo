import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_end.dart';

/// Recurrence-end bound tests (R-TASK-005).
///
/// **Validates: Requirements R-TASK-005**
void main() {
  group('NeverEnds', () {
    test('the never bound is a NeverEnds instance', () {
      expect(RecurrenceEnd.never, isA<NeverEnds>());
    });

    test('all NeverEnds instances are equal with a stable hashCode', () {
      const RecurrenceEnd a = RecurrenceEnd.never;
      final RecurrenceEnd b = RecurrenceEnd.never;
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot('never'));
    });
  });

  group('UntilDate', () {
    test('the until factory builds an UntilDate carrying the date', () {
      final RecurrenceEnd end = RecurrenceEnd.until(LocalDate(2024, 6, 1));
      expect(end, isA<UntilDate>());
      expect((end as UntilDate).date, LocalDate(2024, 6, 1));
    });

    test('two bounds on the same date are equal with equal hashCodes', () {
      final RecurrenceEnd a = RecurrenceEnd.until(LocalDate(2024, 6, 1));
      final RecurrenceEnd b = RecurrenceEnd.until(LocalDate(2024, 6, 1));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('bounds on different dates are unequal', () {
      final RecurrenceEnd a = RecurrenceEnd.until(LocalDate(2024, 6, 1));
      final RecurrenceEnd b = RecurrenceEnd.until(LocalDate(2024, 7, 1));
      expect(a, isNot(b));
      expect(a, isNot(RecurrenceEnd.never));
    });
  });

  group('CountLimit', () {
    test('the count factory builds a CountLimit carrying the count', () {
      final RecurrenceEnd end = RecurrenceEnd.count(3);
      expect(end, isA<CountLimit>());
      expect((end as CountLimit).count, 3);
    });

    test('a count below one is rejected', () {
      expect(() => RecurrenceEnd.count(0), throwsFormatException);
      expect(() => CountLimit(-1), throwsFormatException);
    });

    test('two limits with the same count are equal with equal hashCodes', () {
      expect(CountLimit(5), CountLimit(5));
      expect(CountLimit(5).hashCode, CountLimit(5).hashCode);
    });

    test('limits with different counts are unequal', () {
      expect(CountLimit(5), isNot(CountLimit(6)));
      expect(CountLimit(5), isNot(RecurrenceEnd.never));
    });
  });
}
