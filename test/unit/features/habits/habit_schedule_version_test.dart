import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';
import 'package:forge/features/habits/domain/habit_schedule_version.dart';
import 'package:forge/features/habits/domain/habit_target.dart';

/// Immutable schedule/target version chaining and validation
/// (R-HABIT-001, R-HABIT-003).
void main() {
  HabitScheduleRule rule() => HabitScheduleRule(
    frequency: HabitFrequency.daily,
    scheduleKind: HabitScheduleKind.dated,
    start: LocalDate(2024, 1, 1),
    timezoneId: 'Etc/UTC',
  );

  HabitScheduleVersion version({
    int version = 1,
    int ruleVersion = 1,
    LocalDate? effective,
    LocalDate? closedAt,
  }) => HabitScheduleVersion(
    id: 'v-1',
    habitId: 'habit-1',
    version: version,
    effectiveOccurrenceKey: effective ?? LocalDate(2024, 1, 1),
    rule: rule(),
    target: HabitTarget.boolean(),
    ruleVersion: ruleVersion,
    closedAtOccurrenceKey: closedAt,
  );

  group('validation', () {
    test('rejects a version below 1', () {
      expect(() => version(version: 0), throwsFormatException);
    });

    test('rejects a rule version below 1', () {
      expect(() => version(ruleVersion: 0), throwsFormatException);
    });

    test('rejects a close key before the effective key', () {
      expect(
        () => version(
          effective: LocalDate(2024, 6, 1),
          closedAt: LocalDate(2024, 1, 1),
        ),
        throwsFormatException,
      );
    });
  });

  group('open version', () {
    test('is not closed and has no upper bound', () {
      final HabitScheduleVersion v = version();
      expect(v.isClosed, isFalse);
      expect(v.exclusiveUpperBound, isNull);
      expect(v.predecessorId, isNull);
    });
  });

  group('closed version', () {
    test('is closed and exposes its exclusive upper bound', () {
      final HabitScheduleVersion v = version(closedAt: LocalDate(2024, 3, 1));
      expect(v.isClosed, isTrue);
      expect(v.exclusiveUpperBound, LocalDate(2024, 3, 1));
    });
  });

  test('close() returns a copy pinned at the close key', () {
    final HabitScheduleVersion open = version();
    final HabitScheduleVersion closed = open.close(LocalDate(2024, 4, 1));
    expect(closed.isClosed, isTrue);
    expect(closed.closedAtOccurrenceKey, LocalDate(2024, 4, 1));
    expect(closed.id, open.id);
    expect(closed.version, open.version);
    expect(closed.effectiveOccurrenceKey, open.effectiveOccurrenceKey);
    // The original stays open (immutability).
    expect(open.isClosed, isFalse);
  });
}
