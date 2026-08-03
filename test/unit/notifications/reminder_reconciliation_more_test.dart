import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';

/// Value-equality tests for the reconciliation DTOs (R-NOTIFY-004).
///
/// Complements `reminder_reconciliation_test.dart`, which covers the planner
/// behavior, by exercising the `DesiredSchedule` `==`/`hashCode` contract used
/// to diff against the OS scheduler.
///
/// **Validates: Requirements R-NOTIFY-004**
void main() {
  DesiredSchedule schedule({
    String id = 'r1',
    ReminderCategory category = ReminderCategory.task,
    int fireAtUtc = 1000,
  }) =>
      DesiredSchedule(reminderId: id, category: category, fireAtUtc: fireAtUtc);

  test('schedules with the same id and instant are equal', () {
    expect(schedule(), schedule());
    expect(schedule().hashCode, schedule().hashCode);
  });

  test('the category is not part of the identity diff', () {
    // Only reminderId and fireAtUtc participate in equality.
    expect(
      schedule(category: ReminderCategory.task),
      schedule(category: ReminderCategory.habit),
    );
  });

  test('a different reminder id breaks equality', () {
    expect(schedule(id: 'r1'), isNot(schedule(id: 'r2')));
  });

  test('a different fire instant breaks equality', () {
    expect(schedule(fireAtUtc: 1000), isNot(schedule(fireAtUtc: 2000)));
  });

  test('is not equal to a non-schedule object', () {
    expect(schedule(), isNot('r1'));
  });
}
