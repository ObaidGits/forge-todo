import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/habits/domain/habit_occurrence_engine.dart';
import 'package:forge/features/habits/domain/habit_occurrence_key.dart';
import 'package:forge/features/habits/domain/habit_schedule.dart';
import 'package:forge/features/habits/domain/habit_schedule_version.dart';
import 'package:forge/features/habits/domain/habit_target.dart';

/// Additional occurrence-engine coverage: default day sets, aggregate-daily
/// edge cases, and per-version windowing (R-HABIT-001, R-HABIT-003).
void main() {
  HabitScheduleVersion versionOf(
    HabitScheduleRule rule, {
    required LocalDate effective,
    LocalDate? closedAt,
  }) => HabitScheduleVersion(
    id: 'v-1',
    habitId: 'habit-1',
    version: 1,
    effectiveOccurrenceKey: effective,
    rule: rule,
    target: HabitTarget.boolean(),
    closedAtOccurrenceKey: closedAt,
  );

  group('dated schedules with default day sets', () {
    test('weekly with no selected weekdays uses the start weekday', () {
      // Start is a Monday; with no weekdays it defaults to Mondays only.
      final HabitScheduleRule rule = HabitScheduleRule(
        frequency: HabitFrequency.weekly,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 6, 3),
        timezoneId: 'Etc/UTC',
      );
      final List<HabitOccurrenceKey> keys = HabitOccurrenceEngine.keysBetween(
        rule,
        LocalDate(2024, 6, 3),
        LocalDate(2024, 6, 17),
      );
      expect(keys.map((HabitOccurrenceKey k) => k.value), <String>[
        '2024-06-03',
        '2024-06-10',
        '2024-06-17',
      ]);
    });

    test('monthly with no selected month days uses the start day', () {
      final HabitScheduleRule rule = HabitScheduleRule(
        frequency: HabitFrequency.monthly,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 6, 15),
        timezoneId: 'Etc/UTC',
      );
      final List<HabitOccurrenceKey> keys = HabitOccurrenceEngine.keysBetween(
        rule,
        LocalDate(2024, 6, 1),
        LocalDate(2024, 8, 31),
      );
      expect(keys.map((HabitOccurrenceKey k) => k.value), <String>[
        '2024-06-15',
        '2024-07-15',
        '2024-08-15',
      ]);
    });
  });

  group('aggregate-daily rules produce nothing', () {
    final HabitScheduleRule aggregateDaily = HabitScheduleRule(
      frequency: HabitFrequency.daily,
      scheduleKind: HabitScheduleKind.aggregate,
      start: LocalDate(2024, 1, 1),
      timezoneId: 'Etc/UTC',
    );

    test('isEligiblePeriod is always false', () {
      expect(
        HabitOccurrenceEngine.isEligiblePeriod(
          aggregateDaily,
          LocalDate(2024, 1, 1),
        ),
        isFalse,
      );
    });

    test('keyFor returns null', () {
      expect(
        HabitOccurrenceEngine.keyFor(aggregateDaily, LocalDate(2024, 1, 2)),
        isNull,
      );
    });

    test('keysBetween returns an empty list', () {
      expect(
        HabitOccurrenceEngine.keysBetween(
          aggregateDaily,
          LocalDate(2024, 1, 1),
          LocalDate(2024, 2, 1),
        ),
        isEmpty,
      );
    });
  });

  group('isScheduledDate before start', () {
    test('is false for a date preceding the schedule start', () {
      final HabitScheduleRule rule = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 6, 3),
        timezoneId: 'Etc/UTC',
      );
      expect(
        HabitOccurrenceEngine.isScheduledDate(rule, LocalDate(2024, 6, 1)),
        isFalse,
      );
    });
  });

  group('first', () {
    test('returns the first key of a dated schedule', () {
      final HabitScheduleRule rule = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 6, 3),
        timezoneId: 'Etc/UTC',
      );
      expect(HabitOccurrenceEngine.first(rule)!.value, '2024-06-03');
    });

    test('returns null when the schedule produces no keys', () {
      final HabitScheduleRule aggregateDaily = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      expect(HabitOccurrenceEngine.first(aggregateDaily), isNull);
    });
  });

  group('keysForVersion', () {
    final HabitScheduleRule daily = HabitScheduleRule(
      frequency: HabitFrequency.daily,
      scheduleKind: HabitScheduleKind.dated,
      start: LocalDate(2024, 1, 1),
      timezoneId: 'Etc/UTC',
    );

    test('returns an empty list for a non-positive limit', () {
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
      );
      expect(HabitOccurrenceEngine.keysForVersion(v, limit: 0), isEmpty);
    });

    test('returns up to the limit for an open version', () {
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
      );
      final List<HabitOccurrenceKey> keys =
          HabitOccurrenceEngine.keysForVersion(v, limit: 3);
      expect(keys.map((HabitOccurrenceKey k) => k.value), <String>[
        '2024-01-01',
        '2024-01-02',
        '2024-01-03',
      ]);
    });

    test('skips keys anchored before a mid-period effective key', () {
      // A weekly aggregate whose effective key is mid-week: the enclosing
      // week anchor precedes the effective key and must be skipped.
      final HabitScheduleRule weeklyAggregate = HabitScheduleRule(
        frequency: HabitFrequency.weekly,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 6, 3),
        timezoneId: 'Etc/UTC',
      );
      final HabitScheduleVersion v = versionOf(
        weeklyAggregate,
        effective: LocalDate(2024, 6, 5), // Wednesday
      );
      final List<HabitOccurrenceKey> keys =
          HabitOccurrenceEngine.keysForVersion(v, limit: 2);
      // The 2024-06-03 week anchor is skipped; the next weeks are kept.
      expect(keys.map((HabitOccurrenceKey k) => k.value), <String>[
        '2024-06-10',
        '2024-06-17',
      ]);
    });

    test('stops at a closed version upper bound', () {
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
        closedAt: LocalDate(2024, 1, 4),
      );
      final List<HabitOccurrenceKey> keys =
          HabitOccurrenceEngine.keysForVersion(v, limit: 100);
      expect(keys.map((HabitOccurrenceKey k) => k.value), <String>[
        '2024-01-01',
        '2024-01-02',
        '2024-01-03',
      ]);
    });

    test('returns an empty list when the version governs no keys', () {
      final HabitScheduleRule aggregateDaily = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      final HabitScheduleVersion v = versionOf(
        aggregateDaily,
        effective: LocalDate(2024, 1, 1),
      );
      expect(HabitOccurrenceEngine.keysForVersion(v, limit: 5), isEmpty);
    });
  });

  group('firstForVersion', () {
    test('returns the first governed key', () {
      final HabitScheduleRule daily = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.dated,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
      );
      expect(HabitOccurrenceEngine.firstForVersion(v)!.value, '2024-01-01');
    });

    test('returns null when the version governs no keys', () {
      final HabitScheduleRule aggregateDaily = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      final HabitScheduleVersion v = versionOf(
        aggregateDaily,
        effective: LocalDate(2024, 1, 1),
      );
      expect(HabitOccurrenceEngine.firstForVersion(v), isNull);
    });
  });

  group('nextForVersion', () {
    final HabitScheduleRule daily = HabitScheduleRule(
      frequency: HabitFrequency.daily,
      scheduleKind: HabitScheduleKind.dated,
      start: LocalDate(2024, 1, 1),
      timezoneId: 'Etc/UTC',
    );

    test('returns the next key strictly after the given one', () {
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
      );
      final HabitOccurrenceKey? next = HabitOccurrenceEngine.nextForVersion(
        v,
        HabitOccurrenceKey.dated(LocalDate(2024, 1, 5)),
      );
      expect(next!.value, '2024-01-06');
    });

    test('returns null when the next key reaches the close bound', () {
      final HabitScheduleVersion v = versionOf(
        daily,
        effective: LocalDate(2024, 1, 1),
        closedAt: LocalDate(2024, 1, 6),
      );
      final HabitOccurrenceKey? next = HabitOccurrenceEngine.nextForVersion(
        v,
        HabitOccurrenceKey.dated(LocalDate(2024, 1, 5)),
      );
      expect(next, isNull);
    });

    test('returns null when the version governs no further key', () {
      final HabitScheduleRule aggregateDaily = HabitScheduleRule(
        frequency: HabitFrequency.daily,
        scheduleKind: HabitScheduleKind.aggregate,
        start: LocalDate(2024, 1, 1),
        timezoneId: 'Etc/UTC',
      );
      final HabitScheduleVersion v = versionOf(
        aggregateDaily,
        effective: LocalDate(2024, 1, 1),
      );
      final HabitOccurrenceKey? next = HabitOccurrenceEngine.nextForVersion(
        v,
        HabitOccurrenceKey.dated(LocalDate(2024, 1, 5)),
      );
      expect(next, isNull);
    });
  });
}
