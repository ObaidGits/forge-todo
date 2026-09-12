/// The plain-English weekly recap (R-INSIGHT-001, R-INSIGHT-004).
///
/// Two properties matter more than the arithmetic:
///
/// * **Absent is never zero.** An unlogged day or an empty metric must not render
///   as 0%, which tells the user they failed at something they never started.
/// * **Advice is earned.** The "one thing to change" is null unless a day is
///   genuinely and materially worse than the rest. An app that manufactures a tip
///   every week teaches the user to ignore tips.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/insights/application/weekly_recap.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/insight_trend.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';

/// A fixed weekly window; the recap never reads it, but the domain requires one.
final InsightPeriod _period = InsightPeriod(
  kind: InsightPeriodKind.weekly,
  periodKey: '2026-W33',
  timezoneId: 'Etc/UTC',
  rangeStartUtc: 0,
  rangeEndUtc: 1,
  dayKeys: const <String>['2026-08-10'],
);

PeriodInsight _insight({
  int tasksDone = 0,
  int tasksPlanned = 0,
  int habitsKept = 0,
  int habitsPlanned = 0,
  int focusSeconds = 0,
  int carried = 0,
  int missed = 0,
}) => PeriodInsight(
  period: _period,
  lifeAreaId: null,
  taskCompletion: MetricRatio(numerator: tasksDone, denominator: tasksPlanned),
  habitConsistency: MetricRatio(
    numerator: habitsKept,
    denominator: habitsPlanned,
  ),
  combinedFocusStudySeconds: focusSeconds,
  focusStudyOverlapSeconds: 0,
  // The domain enforces carried <= missed: work can only be carried forward if
  // it was missed in the first place.
  missedCount: missed > carried ? missed : carried,
  carriedCount: carried,
  metricPolicyNumber: MetricPolicyV1.number,
  sourceWatermarkCommitSeq: 1,
  closedDayCount: 7,
  memberDayCount: 7,
);

RecapDay _day(int weekday, {int? done, int? planned}) => done == null
    ? RecapDay.unlogged(dayKey: '2026-08-0$weekday', weekdayIndex: weekday)
    : RecapDay(
        dayKey: '2026-08-0$weekday',
        weekdayIndex: weekday,
        completed: done,
        planned: planned,
      );

/// A week where every day is comfortably similar, so nothing should stand out.
List<RecapDay> _evenWeek() => <RecapDay>[
  for (int i = 1; i <= 7; i++) _day(i, done: 3, planned: 4),
];

void main() {
  group('headline numbers', () {
    test('carries the counts a sentence is built from', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(
            tasksDone: 18,
            tasksPlanned: 24,
            habitsKept: 5,
            habitsPlanned: 6,
            focusSeconds: 22800,
            carried: 6,
          ),
        ),
        days: _evenWeek(),
      );

      expect(recap.tasksCompleted, 18);
      expect(recap.tasksPlanned, 24);
      expect(recap.habitsKept, 5);
      expect(recap.habitsPlanned, 6);
      expect(recap.focusSeconds, 22800);
      expect(recap.movedToNextPeriod, 6);
    });

    test('an empty week reports no data rather than a week of zeroes', () {
      // The screen must be able to say "nothing logged yet". Rendering 0% would
      // tell the user they failed at something they never started.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[for (int i = 1; i <= 7; i++) _day(i)],
      );

      expect(recap.hasAnyData, isFalse);
    });

    test('a week with only focus time still counts as data', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(focusSeconds: 600),
        ),
        days: <RecapDay>[for (int i = 1; i <= 7; i++) _day(i)],
      );

      expect(recap.hasAnyData, isTrue);
    });
  });

  group('comparisons', () {
    test('a first week is unknown, not a decline', () {
      // With no previous period there is nothing to compare against, and showing
      // a red downward arrow on someone's first week would be actively wrong.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(tasksDone: 5, tasksPlanned: 10),
        ),
        days: _evenWeek(),
      );

      expect(recap.tasksChange.change, RecapChange.unknown);
      expect(recap.focusChange.change, RecapChange.unknown);
    });

    test('more finished tasks is better, and reports the delta', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(tasksDone: 18, tasksPlanned: 24),
          previous: _insight(tasksDone: 14, tasksPlanned: 24),
        ),
        days: _evenWeek(),
      );

      expect(recap.tasksChange.change, RecapChange.better);
      expect(recap.tasksChange.deltaCount, 4);
    });

    test('an identical week is the same, not better', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(tasksDone: 10, tasksPlanned: 20),
          previous: _insight(tasksDone: 10, tasksPlanned: 20),
        ),
        days: _evenWeek(),
      );

      expect(recap.tasksChange.change, RecapChange.same);
      expect(recap.tasksChange.deltaCount, 0);
    });

    test('MORE carried work is worse, even though the number rose', () {
      // The one metric where up is bad. Treating every rise as an improvement
      // would congratulate the user for falling behind.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(carried: 8),
          previous: _insight(carried: 3),
        ),
        days: _evenWeek(),
      );

      expect(recap.movedChange.change, RecapChange.worse);
      expect(recap.movedChange.deltaCount, 5);
    });

    test('less carried work is better', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(carried: 2),
          previous: _insight(carried: 7),
        ),
        days: _evenWeek(),
      );

      expect(recap.movedChange.change, RecapChange.better);
    });

    test('a habit ratio that barely moved reports as the same', () {
      // Half a percentage point is not a change the user did anything about.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(habitsKept: 200, habitsPlanned: 400),
          previous: _insight(habitsKept: 201, habitsPlanned: 400),
        ),
        days: _evenWeek(),
      );

      expect(recap.habitsChange.change, RecapChange.same);
    });
  });

  group('the one thing to change is earned, not generated', () {
    test('an even week names no worst day', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: _evenWeek(),
      );

      expect(
        recap.worstDay,
        isNull,
        reason: 'nothing stood out, so the app must not invent advice',
      );
    });

    test('a clearly bad day is named', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[
          _day(1, done: 4, planned: 4),
          _day(2, done: 4, planned: 4),
          _day(3, done: 3, planned: 4),
          _day(4, done: 4, planned: 4),
          // Friday: 1 of 7.
          _day(5, done: 1, planned: 7),
          _day(6, done: 2, planned: 2),
          _day(7, done: 2, planned: 2),
        ],
      );

      expect(recap.worstDay, isNotNull);
      expect(recap.worstDay!.weekdayIndex, 5);
      expect(recap.worstDay!.completed, 1);
      expect(recap.worstDay!.planned, 7);
    });

    test('a bad day with too few tasks is not named', () {
      // One unfinished task is noise. Naming it would make the advice feel
      // arbitrary, and being wrong once costs the feature its credibility.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[
          _day(1, done: 4, planned: 4),
          _day(2, done: 4, planned: 4),
          _day(3, done: 4, planned: 4),
          _day(4, done: 0, planned: 1),
          _day(5, done: 4, planned: 4),
        ],
      );

      expect(recap.worstDay, isNull);
    });

    test('fewer than three logged days cannot establish a pattern', () {
      // With two days, the lower one is always "the worst" whether or not it
      // means anything.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[
          _day(1, done: 5, planned: 5),
          _day(2, done: 0, planned: 5),
          _day(3),
          _day(4),
        ],
      );

      expect(recap.worstDay, isNull);
    });

    test('a uniformly hard week names nobody', () {
      // Everyone had a bad week; no single day is the problem, so there is no
      // useful advice to give.
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[
          for (int i = 1; i <= 5; i++) _day(i, done: 1, planned: 5),
        ],
      );

      expect(recap.worstDay, isNull);
    });

    test('unlogged days are ignored when judging, not counted as failures', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: <RecapDay>[
          _day(1, done: 4, planned: 4),
          _day(2, done: 4, planned: 4),
          _day(3, done: 4, planned: 4),
          _day(4),
          _day(5),
        ],
      );

      expect(
        recap.worstDay,
        isNull,
        reason: 'an unlogged day is not a bad day',
      );
    });
  });

  group('day strip', () {
    test('an unlogged day has no ratio and no data', () {
      final RecapDay day = _day(3);

      expect(day.hasData, isFalse);
      expect(day.ratio, isNull);
    });

    test('a day with nothing planned has no ratio rather than 0%', () {
      final RecapDay day = _day(3, done: 0, planned: 0);

      expect(day.ratio, isNull);
    });

    test('a logged day exposes its fraction', () {
      expect(_day(3, done: 3, planned: 4).ratio, closeTo(0.75, 0.001));
    });
  });

  group('tone', () {
    test('a good week is described as one', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(tasksDone: 18, tasksPlanned: 24),
        ),
        days: _evenWeek(),
      );

      expect(recap.wentWell, isTrue);
    });

    test('a thin week is not congratulated', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(
          current: _insight(tasksDone: 2, tasksPlanned: 20),
        ),
        days: _evenWeek(),
      );

      expect(recap.wentWell, isFalse);
    });

    test('an empty week is not judged at all', () {
      final WeeklyRecap recap = buildWeeklyRecap(
        comparison: PeriodInsightComparison(current: _insight()),
        days: _evenWeek(),
      );

      expect(recap.wentWell, isFalse);
    });
  });
}
