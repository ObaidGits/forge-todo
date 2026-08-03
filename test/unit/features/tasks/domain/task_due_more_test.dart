import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/tasks/domain/task_due.dart';

/// Additional due-form value-equality tests (R-TASK-004).
///
/// Complements `task_due_test.dart`, which covers accessors and validation, by
/// exercising the `==`/`hashCode` contracts of the concrete due forms.
///
/// **Validates: Requirements R-TASK-004**
void main() {
  group('DateDue equality', () {
    test('two date dues on the same date are equal with equal hashCodes', () {
      final TaskDue a = TaskDue.onDate('2024-06-01');
      final TaskDue b = TaskDue.onDate('2024-06-01');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('date dues on different dates are unequal', () {
      expect(TaskDue.onDate('2024-06-01'), isNot(TaskDue.onDate('2024-06-02')));
    });

    test('a date due is not equal to a non-DateDue value', () {
      expect(TaskDue.onDate('2024-06-01'), isNot(TaskDue.none));
      expect(TaskDue.onDate('2024-06-01'), isNot('2024-06-01'));
    });
  });

  group('InstantDue equality', () {
    TaskDue at(int micros, String tz) =>
        TaskDue.atInstant(utcMicros: micros, timezoneId: tz);

    test('instant dues with the same instant and zone are equal', () {
      final TaskDue a = at(1000, 'Europe/London');
      final TaskDue b = at(1000, 'Europe/London');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different instant breaks equality', () {
      expect(at(1000, 'Europe/London'), isNot(at(2000, 'Europe/London')));
    });

    test('a different timezone breaks equality', () {
      expect(at(1000, 'Europe/London'), isNot(at(1000, 'America/New_York')));
    });

    test('an instant due is not equal to a non-InstantDue value', () {
      expect(at(1000, 'Europe/London'), isNot(TaskDue.none));
      expect(at(1000, 'Europe/London'), isNot(1000));
    });
  });
}
