import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/home/application/home_query_service.dart';

import 'wave6_home_integration_support.dart';

/// Real Drift-backed tests for the fitness per-day activity projection behind
/// the strength panel's Fitness row and its contribution to the heat streak
/// strip.
///
/// **Validates: Requirements R-HOME-001, R-FIT-001, R-FIT-002, R-FIT-003,
/// R-FIT-004, R-GEN-001, R-GEN-004, UXR-FND-007** — the read comes from the
/// local generation, counts only logged workout sessions, buckets them onto the
/// caller's planning-day grid rather than `DateTime.now()`, and keeps "never
/// trained" distinct from "cold for N days".
void main() {
  late Wave6HomeHarness h;

  // The planning day the assertions are written against.
  final DateTime anchor = DateTime.utc(2024, 6, 15, 9);

  int microsDaysAgo(int days, {int hour = 7}) => anchor
      .subtract(Duration(days: days))
      .copyWith(
        hour: hour,
        minute: 0,
        second: 0,
        millisecond: 0,
        microsecond: 0,
      )
      .microsecondsSinceEpoch;

  String isoDaysAgo(int days) {
    final DateTime d = anchor.subtract(Duration(days: days));
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  ActivityWindow windowOf(int dayCount) => ActivityWindow.endingAt(
    lastDateIso: h.planningDate,
    lastDayStartUtcMicros: h.dayStartUtcMicros,
    dayCount: dayCount,
  );

  setUp(() async {
    h = await Wave6HomeHarness.open(initialUtc: anchor);
  });

  tearDown(() async {
    await h.close();
  });

  group('the fitness daily-activity contract (R-HOME-001, R-FIT-001)', () {
    test(
      'buckets workout sessions onto the supplied planning-day grid',
      () async {
        await h.logWorkout(startedAtUtc: microsDaysAgo(0), seed: 'w-today');
        await h.logWorkout(startedAtUtc: microsDaysAgo(1), seed: 'w-yday-a');
        await h.logWorkout(
          startedAtUtc: microsDaysAgo(1, hour: 19),
          seed: 'w-yday-b',
        );

        final DailyActivity activity = await h.fitnessReads.dailyActivity(
          h.profileId,
          window: windowOf(3),
        );
        expect(activity.counts, <int>[0, 2, 1]);
        expect(activity.countFor(isoDaysAgo(0)), 1);
        expect(activity.countFor(isoDaysAgo(1)), 2);
        expect(activity.countFor(isoDaysAgo(2)), 0);
        expect(activity.lastActiveDateIso, isoDaysAgo(0));
        expect(activity.maximum, 2);
        expect(activity.total, 3);
      },
    );

    test('a day boundary is half-open: the first instant of the planning day '
        'belongs to that day, the last instant before it does not', () async {
      // Exactly midnight UTC today, and one microsecond earlier.
      await h.logWorkout(
        startedAtUtc: h.dayStartUtcMicros,
        seed: 'w-boundary-in',
      );
      await h.logWorkout(
        startedAtUtc: h.dayStartUtcMicros - 1,
        seed: 'w-boundary-out',
      );

      final DailyActivity activity = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(2),
      );
      expect(activity.counts, <int>[1, 1]);
    });

    test('a workout older than the window is still found by the unbounded '
        'lookback, so a long gap is reported honestly', () async {
      // 40 days is outside the 30-day heat-streak window.
      await h.logWorkout(startedAtUtc: microsDaysAgo(40), seed: 'w-ancient');

      final DailyActivity activity = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(HomeQueryService.heatStreakDays),
      );
      expect(activity.total, 0, reason: 'nothing inside the window');
      expect(activity.hasActivityInWindow, isFalse);
      expect(activity.lastActiveDateIso, isoDaysAgo(40));
    });

    test('a profile that never logged a workout reports null, never a long '
        'cold spell', () async {
      final DailyActivity activity = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(HomeQueryService.heatStreakDays),
      );
      expect(activity.total, 0);
      expect(activity.lastActiveDateIso, isNull);
    });

    test('a life-area filter narrows the projection', () async {
      await h.logWorkout(startedAtUtc: microsDaysAgo(0), seed: 'w-scoped');

      final DailyActivity mine = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(2),
        lifeAreaId: h.lifeAreaId,
      );
      expect(mine.total, 1);
      expect(mine.lastActiveDateIso, isoDaysAgo(0));

      final DailyActivity other = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(2),
        lifeAreaId: LifeAreaId('area-does-not-exist'),
      );
      expect(other.total, 0);
      expect(other.lastActiveDateIso, isNull);
    });

    test('the life-area filter also scopes the unbounded lookback', () async {
      await h.logWorkout(startedAtUtc: microsDaysAgo(40), seed: 'w-old-scoped');

      final DailyActivity mine = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(5),
        lifeAreaId: h.lifeAreaId,
      );
      expect(mine.lastActiveDateIso, isoDaysAgo(40));

      final DailyActivity other = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(5),
        lifeAreaId: LifeAreaId('area-does-not-exist'),
      );
      expect(other.lastActiveDateIso, isNull);
    });

    test('a weigh-in is tracking, not training: body measurements never count '
        '(R-FIT-002, R-FIT-004)', () async {
      await h.recordBodyWeight(measuredAtUtc: microsDaysAgo(0), seed: 'bw');

      final DailyActivity activity = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(3),
      );
      expect(activity.total, 0);
      expect(activity.lastActiveDateIso, isNull);
    });

    test('hydration logging never counts, so one thirsty day cannot dominate '
        'the reading (R-FIT-003)', () async {
      for (int i = 0; i < 8; i += 1) {
        await h.logWater(
          occurredAtUtc: microsDaysAgo(0, hour: 8 + i),
          seed: 'water-$i',
        );
      }

      final DailyActivity activity = await h.fitnessReads.dailyActivity(
        h.profileId,
        window: windowOf(3),
      );
      expect(activity.total, 0);
      expect(activity.maximum, 0);
      expect(activity.lastActiveDateIso, isNull);
    });
  });

  group('the Fitness dimension on Today (C3)', () {
    Future<DimensionActivity> fitnessAfterWorkoutDaysAgo(int days) async {
      await h.logWorkout(startedAtUtc: microsDaysAgo(days), seed: 'w-$days');
      final HomeTodayContent content = await h.loadToday();
      return content.activityFor(HomeDimension.fitness)!;
    }

    test('Fitness is available once the contract is wired', () async {
      final DimensionActivity fitness = (await h.loadToday()).activityFor(
        HomeDimension.fitness,
      )!;
      expect(fitness.available, isTrue);
      expect(fitness.hasNoDataYet, isTrue);
      expect(fitness.isCoolingDown, isFalse);
    });

    test(
      'exactly three days since the last workout reads as cooling down',
      () async {
        final DimensionActivity fitness = await fitnessAfterWorkoutDaysAgo(3);
        expect(fitness.lastActivityDateIso, isoDaysAgo(3));
        expect(fitness.daysSinceLastActivity, 3);
        expect(fitness.isCoolingDown, isTrue);
      },
    );

    test('two days since the last workout is not yet cooling down', () async {
      final DimensionActivity fitness = await fitnessAfterWorkoutDaysAgo(2);
      expect(fitness.lastActivityDateIso, isoDaysAgo(2));
      expect(fitness.daysSinceLastActivity, 2);
      expect(fitness.isCoolingDown, isFalse);
    });

    test('a workout today is zero days old and never cooling', () async {
      final DimensionActivity fitness = await fitnessAfterWorkoutDaysAgo(0);
      expect(fitness.daysSinceLastActivity, 0);
      expect(fitness.isCoolingDown, isFalse);
      expect(fitness.hasEverBeenActive, isTrue);
    });

    test('a workout older than the strip window still cools the dimension '
        'rather than reading as no data', () async {
      final DimensionActivity fitness = await fitnessAfterWorkoutDaysAgo(40);
      expect(fitness.lastActivityDateIso, isoDaysAgo(40));
      expect(fitness.daysSinceLastActivity, 40);
      expect(fitness.isCoolingDown, isTrue);
      expect(fitness.hasNoDataYet, isFalse);
    });
  });

  group('workouts join the cross-app heat streak strip (C5)', () {
    test('a logged workout adds to its day sum alongside the other three '
        'dimensions', () async {
      // One task completed today.
      final String taskId = await h.createTask('Ship it', seed: 't');
      await h.completeTask(taskId, seed: 't-done');
      // Two workouts today and one four days ago.
      await h.logWorkout(startedAtUtc: microsDaysAgo(0), seed: 'w-a');
      await h.logWorkout(startedAtUtc: microsDaysAgo(0, hour: 18), seed: 'w-b');
      await h.logWorkout(startedAtUtc: microsDaysAgo(4), seed: 'w-c');
      // Water and a weigh-in on a day with no workout must stay cold.
      await h.recordBodyWeight(measuredAtUtc: microsDaysAgo(2), seed: 'bw');
      await h.logWater(occurredAtUtc: microsDaysAgo(2), seed: 'water');

      final HeatStreakWindow strip = (await h.loadToday()).heatStreak;
      int forgedOn(int daysAgo) => strip.days
          .firstWhere((HeatStreakDay d) => d.dateIso == isoDaysAgo(daysAgo))
          .forged;

      expect(forgedOn(0), 3, reason: 'one task + two workouts');
      expect(forgedOn(4), 1, reason: 'one workout');
      expect(forgedOn(2), 0, reason: 'water and a weigh-in are not training');
      expect(strip.total, 4);
      expect(strip.maximum, 3);
    });
  });
}
