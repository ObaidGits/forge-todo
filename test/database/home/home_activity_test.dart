import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/home/application/home_query_service.dart';
import 'package:forge/features/tasks/domain/task_due.dart';

import 'wave6_home_integration_support.dart';

/// Real Drift-backed tests for the per-day activity projections behind the
/// strength panel's cooling-down reading (C3) and the heat streak strip (C5).
///
/// **Validates: Requirements R-HOME-001, R-HOME-002, R-GEN-001, R-GEN-004,
/// UXR-FND-007** — the reads come from the local generation, are bucketed onto
/// the caller's planning-day grid rather than `DateTime.now()`, and keep "never
/// recorded" distinct from "cold for N days".
void main() {
  late Wave6HomeHarness h;

  // The planning day the assertions are written against.
  final DateTime anchor = DateTime.utc(2024, 6, 15, 9);

  /// Runs [body] with the fake clock rewound [days] days, then restores it, so
  /// activity can be recorded on a chosen earlier day.
  Future<void> onDaysAgo(int days, Future<void> Function() body) async {
    h.clock.setUtc(anchor.subtract(Duration(days: days)));
    await body();
    h.clock.setUtc(anchor);
  }

  String isoDaysAgo(int days) {
    final DateTime d = anchor.subtract(Duration(days: days));
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  setUp(() async {
    h = await Wave6HomeHarness.open(initialUtc: anchor);
  });

  tearDown(() async {
    await h.close();
  });

  group('Work dimension cooling-down boundary (C3)', () {
    Future<DimensionActivity> workAfterCompletingDaysAgo(int days) async {
      await onDaysAgo(days, () async {
        final String id = await h.createTask('Old work', seed: 'old-$days');
        await h.completeTask(id, seed: 'done-$days');
      });
      final HomeTodayContent content = await h.loadToday();
      return content.activityFor(HomeDimension.work)!;
    }

    test(
      'exactly three days without a completion reads as cooling down',
      () async {
        final DimensionActivity work = await workAfterCompletingDaysAgo(3);
        expect(work.available, isTrue);
        expect(work.lastActivityDateIso, isoDaysAgo(3));
        expect(work.daysSinceLastActivity, 3);
        expect(work.isCoolingDown, isTrue);
      },
    );

    test('two days without a completion is not yet cooling down', () async {
      final DimensionActivity work = await workAfterCompletingDaysAgo(2);
      expect(work.lastActivityDateIso, isoDaysAgo(2));
      expect(work.daysSinceLastActivity, 2);
      expect(work.isCoolingDown, isFalse);
    });

    test('a completion today is zero days old and never cooling', () async {
      final String id = await h.createTask('Today work', seed: 'now');
      await h.completeTask(id, seed: 'done-now');
      final DimensionActivity work = (await h.loadToday()).activityFor(
        HomeDimension.work,
      )!;
      expect(work.daysSinceLastActivity, 0);
      expect(work.isCoolingDown, isFalse);
      expect(work.hasEverBeenActive, isTrue);
    });

    test('an open task is not activity: only completions count', () async {
      await h.createTask(
        'Never finished',
        due: TaskDue.onDate('2024-06-15'),
        seed: 'open',
      );
      final DimensionActivity work = (await h.loadToday()).activityFor(
        HomeDimension.work,
      )!;
      expect(work.hasNoDataYet, isTrue);
      expect(work.isCoolingDown, isFalse);
    });

    test('a profile that never completed anything reads as no data yet, not '
        'as a long cold spell', () async {
      final DimensionActivity work = (await h.loadToday()).activityFor(
        HomeDimension.work,
      )!;
      expect(work.available, isTrue);
      expect(work.lastActivityDateIso, isNull);
      expect(work.daysSinceLastActivity, isNull);
      expect(work.hasNoDataYet, isTrue);
      expect(work.isCoolingDown, isFalse);
    });

    test('activity older than the strip window is still found, so a long gap '
        'is reported honestly instead of as no data', () async {
      // 40 days is outside the 30-day heat-streak window.
      await onDaysAgo(40, () async {
        final String id = await h.createTask('Ancient', seed: 'ancient');
        await h.completeTask(id, seed: 'ancient-done');
      });
      final HomeTodayContent content = await h.loadToday();
      final DimensionActivity work = content.activityFor(HomeDimension.work)!;
      expect(work.lastActivityDateIso, isoDaysAgo(40));
      expect(work.daysSinceLastActivity, 40);
      expect(work.isCoolingDown, isTrue);
      expect(work.hasNoDataYet, isFalse);
      // The strip itself stays entirely cold: the completion is out of range.
      expect(content.heatStreak.hasData, isFalse);
    });
  });

  group('Habits and Study dimensions (C3)', () {
    test(
      'a habit check-in three days ago cools the Habits dimension',
      () async {
        await onDaysAgo(3, () async {
          final HabitId habit = await h.createDailyHabit(
            'Stretch',
            seed: 'habit-old',
          );
          await h.checkInBooleanHabit(habit, seed: 'checkin-old');
        });
        final DimensionActivity habits = (await h.loadToday()).activityFor(
          HomeDimension.habits,
        )!;
        expect(habits.lastActivityDateIso, isoDaysAgo(3));
        expect(habits.daysSinceLastActivity, 3);
        expect(habits.isCoolingDown, isTrue);
      },
    );

    test(
      'a study session two days ago keeps the Study dimension warm',
      () async {
        final String resource = await h.createResource('Algebra', seed: 'res');
        final int startedAt = anchor
            .subtract(const Duration(days: 2))
            .microsecondsSinceEpoch;
        await h.logStudySession(
          resource,
          startedAtUtc: startedAt,
          endedAtUtc: startedAt + const Duration(minutes: 30).inMicroseconds,
          seed: 'study',
        );
        final DimensionActivity study = (await h.loadToday()).activityFor(
          HomeDimension.study,
        )!;
        expect(study.lastActivityDateIso, isoDaysAgo(2));
        expect(study.daysSinceLastActivity, 2);
        expect(study.isCoolingDown, isFalse);
      },
    );
  });

  group('Fitness now has a home-wired source (C3)', () {
    test('Fitness reports available with no data yet on a fresh profile, not '
        'unavailable', () async {
      final DimensionActivity fitness = (await h.loadToday()).activityFor(
        HomeDimension.fitness,
      )!;
      expect(fitness.available, isTrue);
      expect(fitness.hasNoDataYet, isTrue);
      expect(fitness.isCoolingDown, isFalse);
    });

    test('Fitness falls back to unavailable when the contract is not wired, so '
        'a harness without it never implies neglect', () async {
      final HomeQueryService unwired = HomeQueryService(
        h.taskQuery,
        habits: h.habitQuery,
        learningActivity: h.learningReads,
        focusActivity: h.focusReads,
      );
      final HomeTodayContent content = await unwired.today(
        profileId: h.profileId,
        currentPlanningDate: h.planningDate,
        dayStartUtcMicros: h.dayStartUtcMicros,
        nowUtcMicros: h.nowUtcMicros,
      );
      final DimensionActivity fitness = content.activityFor(
        HomeDimension.fitness,
      )!;
      expect(fitness.available, isFalse);
      expect(fitness.isCoolingDown, isFalse);
      expect(fitness.hasNoDataYet, isFalse);
    });
  });

  group('cross-app heat streak strip (C5)', () {
    test(
      'projects a 30-day window ending on the planning date, oldest first',
      () async {
        final HeatStreakWindow strip = (await h.loadToday()).heatStreak;
        expect(strip.days, hasLength(HomeQueryService.heatStreakDays));
        expect(strip.days.last.dateIso, isoDaysAgo(0));
        expect(strip.days.first.dateIso, isoDaysAgo(29));
        // Stable ascending order with no gaps.
        for (int i = 1; i < strip.days.length; i += 1) {
          expect(
            strip.days[i].dateIso.compareTo(strip.days[i - 1].dateIso),
            1,
            reason: 'days must be strictly ascending',
          );
        }
        expect(strip.metricPolicyVersion, 'v1');
      },
    );

    test('sums tasks, habits, study, focus, and workouts per day', () async {
      // Two tasks completed today.
      for (int i = 0; i < 2; i += 1) {
        final String id = await h.createTask('Task $i', seed: 'today-$i');
        await h.completeTask(id, seed: 'today-done-$i');
      }
      // One task completed and one habit checked in four days ago.
      await onDaysAgo(4, () async {
        final String id = await h.createTask('Older', seed: 'older');
        await h.completeTask(id, seed: 'older-done');
        final HabitId habit = await h.createDailyHabit(
          'Read',
          seed: 'habit-strip',
        );
        await h.checkInBooleanHabit(habit, seed: 'checkin-strip');
      });
      // One focus session started five days ago.
      await onDaysAgo(5, () async {
        await h.startFocus(seed: 'focus-strip');
      });
      // One study session logged six days ago.
      final String resource = await h.createResource('Physics', seed: 'res2');
      final int studyStart = anchor
          .subtract(const Duration(days: 6))
          .microsecondsSinceEpoch;
      await h.logStudySession(
        resource,
        startedAtUtc: studyStart,
        endedAtUtc: studyStart + const Duration(minutes: 20).inMicroseconds,
        seed: 'study2',
      );
      // One workout logged seven days ago.
      await h.logWorkout(
        startedAtUtc: anchor
            .subtract(const Duration(days: 7))
            .microsecondsSinceEpoch,
        seed: 'workout-strip',
      );

      final HeatStreakWindow strip = (await h.loadToday()).heatStreak;
      int forgedOn(int daysAgo) => strip.days
          .firstWhere((HeatStreakDay d) => d.dateIso == isoDaysAgo(daysAgo))
          .forged;

      expect(forgedOn(0), 2, reason: 'two task completions today');
      expect(forgedOn(4), 2, reason: 'one task + one habit occurrence');
      expect(forgedOn(5), 1, reason: 'one focus session');
      expect(forgedOn(6), 1, reason: 'one study session');
      expect(forgedOn(7), 1, reason: 'one workout session');
      expect(forgedOn(3), 0, reason: 'a genuinely cold day');
      expect(strip.total, 7);
      // Self-relative normalization against the window own busiest day.
      expect(strip.maximum, 2);
      expect(strip.hasData, isTrue);
      expect(
        strip.fractionOf(
          strip.days.firstWhere(
            (HeatStreakDay d) => d.dateIso == isoDaysAgo(5),
          ),
        ),
        0.5,
      );
    });

    test(
      'a fresh profile reports an all-cold window, not a missing one',
      () async {
        final HeatStreakWindow strip = (await h.loadToday()).heatStreak;
        expect(strip.days, hasLength(HomeQueryService.heatStreakDays));
        expect(strip.total, 0);
        expect(strip.hasData, isFalse);
        expect(strip.days.every((HeatStreakDay d) => d.isCold), isTrue);
      },
    );
  });

  group('the tasks daily-activity contract (R-HOME-001)', () {
    test('buckets completions onto the supplied planning-day grid', () async {
      await onDaysAgo(1, () async {
        final String id = await h.createTask('Yesterday', seed: 'y');
        await h.completeTask(id, seed: 'y-done');
      });
      final String id = await h.createTask('Today', seed: 't');
      await h.completeTask(id, seed: 't-done');

      final ActivityWindow window = ActivityWindow.endingAt(
        lastDateIso: h.planningDate,
        lastDayStartUtcMicros: h.dayStartUtcMicros,
        dayCount: 3,
      );
      final DailyActivity activity = await h.taskQuery.dailyActivity(
        profileId: h.profileId,
        window: window,
      );
      expect(activity.counts, <int>[0, 1, 1]);
      expect(activity.countFor(isoDaysAgo(0)), 1);
      expect(activity.countFor(isoDaysAgo(1)), 1);
      expect(activity.countFor(isoDaysAgo(2)), 0);
      expect(activity.lastActiveDateIso, isoDaysAgo(0));
      expect(activity.maximum, 1);
    });

    test('a life-area filter narrows the projection', () async {
      final String id = await h.createTask('Scoped', seed: 's');
      await h.completeTask(id, seed: 's-done');
      final ActivityWindow window = ActivityWindow.endingAt(
        lastDateIso: h.planningDate,
        lastDayStartUtcMicros: h.dayStartUtcMicros,
        dayCount: 2,
      );
      final DailyActivity mine = await h.taskQuery.dailyActivity(
        profileId: h.profileId,
        window: window,
        lifeAreaId: h.lifeAreaId,
      );
      expect(mine.total, 1);
      final DailyActivity other = await h.taskQuery.dailyActivity(
        profileId: h.profileId,
        window: window,
        lifeAreaId: LifeAreaId('area-does-not-exist'),
      );
      expect(other.total, 0);
      expect(other.lastActiveDateIso, isNull);
    });
  });

  group('the habits daily-activity contract (R-HABIT-003)', () {
    test(
      'counts completed occurrences across habits, ignoring open ones',
      () async {
        final HabitId a = await h.createDailyHabit('Water', seed: 'h-a');
        await h.createDailyHabit('Journal', seed: 'h-b'); // never checked in
        await h.checkInBooleanHabit(a, seed: 'h-a-in');

        final ActivityWindow window = ActivityWindow.endingAt(
          lastDateIso: h.planningDate,
          lastDayStartUtcMicros: h.dayStartUtcMicros,
          dayCount: 2,
        );
        final DailyActivity activity = await h.habitQuery.dailyActivity(
          profileId: h.profileId,
          window: window,
        );
        expect(activity.countFor(isoDaysAgo(0)), 1);
        expect(activity.total, 1);
        expect(activity.lastActiveDateIso, isoDaysAgo(0));
      },
    );

    test('reports no data at all when nothing was ever completed', () async {
      await h.createDailyHabit('Untouched', seed: 'h-c');
      final ActivityWindow window = ActivityWindow.endingAt(
        lastDateIso: h.planningDate,
        lastDayStartUtcMicros: h.dayStartUtcMicros,
        dayCount: 5,
      );
      final DailyActivity activity = await h.habitQuery.dailyActivity(
        profileId: h.profileId,
        window: window,
      );
      expect(activity.total, 0);
      expect(activity.lastActiveDateIso, isNull);
    });
  });
}
