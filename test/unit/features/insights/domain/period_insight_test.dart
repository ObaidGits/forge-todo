import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';

/// A [PeriodInsight] is an explainable aggregate (R-INSIGHT-001, R-INSIGHT-002):
/// it validates its counts, exposes an honest no-data empty form, and attaches
/// derived goal progress without disturbing its close-derived metrics.
void main() {
  InsightPeriod period() => InsightPeriod.weekly(
    LocalDate(2024, 6, 5),
    timezoneId: 'UTC',
    rangeStartUtc: 0,
    rangeEndUtc: 10,
  );

  PeriodInsight build({
    MetricRatio? taskCompletion,
    int missedCount = 0,
    int carriedCount = 0,
    int combinedFocusStudySeconds = 0,
    int focusStudyOverlapSeconds = 0,
    int closedDayCount = 0,
    int memberDayCount = 7,
    String? lifeAreaId,
  }) => PeriodInsight(
    period: period(),
    lifeAreaId: lifeAreaId,
    taskCompletion: taskCompletion ?? const MetricRatio.empty(),
    missedCount: missedCount,
    carriedCount: carriedCount,
    habitConsistency: const MetricRatio.empty(),
    combinedFocusStudySeconds: combinedFocusStudySeconds,
    focusStudyOverlapSeconds: focusStudyOverlapSeconds,
    metricPolicyNumber: 1,
    sourceWatermarkCommitSeq: 0,
    closedDayCount: closedDayCount,
    memberDayCount: memberDayCount,
  );

  PeriodInsight populated() => build(
    taskCompletion: MetricRatio(numerator: 3, denominator: 4),
    missedCount: 2,
    carriedCount: 1,
    combinedFocusStudySeconds: 100,
    focusStudyOverlapSeconds: 10,
    closedDayCount: 5,
    lifeAreaId: 'area-1',
  );

  group('validation', () {
    test('rejects negative missed/carried counts', () {
      expect(() => build(missedCount: -1), throwsFormatException);
    });

    test('rejects carried exceeding missed', () {
      expect(
        () => build(missedCount: 1, carriedCount: 2),
        throwsFormatException,
      );
    });

    test('rejects negative combined-time seconds', () {
      expect(() => build(combinedFocusStudySeconds: -1), throwsFormatException);
    });

    test('rejects negative day counts', () {
      expect(
        () => build(closedDayCount: -1, memberDayCount: 7),
        throwsFormatException,
      );
    });

    test('rejects closed days exceeding member days', () {
      expect(
        () => build(closedDayCount: 8, memberDayCount: 7),
        throwsFormatException,
      );
    });
  });

  test('empty is wholly no-data with no watermark', () {
    final PeriodInsight empty = PeriodInsight.empty(period());
    expect(empty.hasClosedData, isFalse);
    expect(empty.closedDayCount, 0);
    expect(empty.memberDayCount, 7);
    expect(empty.sourceWatermarkCommitSeq, 0);
    expect(empty.taskCompletion.hasData, isFalse);
    expect(empty.metricPolicyNumber, MetricPolicyV1.number);
  });

  test('hasClosedData and metricPolicyVersion are derived', () {
    final PeriodInsight i = populated();
    expect(i.hasClosedData, isTrue);
    expect(i.metricPolicyVersion, 'metric-policy-v1');
  });

  test('withGoalProgress attaches a summary and preserves every metric', () {
    final GoalProgressSummary summary = GoalProgressSummary.empty(period());
    final PeriodInsight original = populated();
    final PeriodInsight withGoal = original.withGoalProgress(summary);
    expect(withGoal.goalProgress, same(summary));
    expect(withGoal.taskCompletion, original.taskCompletion);
    expect(withGoal.missedCount, original.missedCount);
    expect(withGoal.carriedCount, original.carriedCount);
    expect(withGoal.habitConsistency, original.habitConsistency);
    expect(
      withGoal.combinedFocusStudySeconds,
      original.combinedFocusStudySeconds,
    );
    expect(
      withGoal.focusStudyOverlapSeconds,
      original.focusStudyOverlapSeconds,
    );
    expect(
      withGoal.sourceWatermarkCommitSeq,
      original.sourceWatermarkCommitSeq,
    );
    expect(withGoal.closedDayCount, original.closedDayCount);
    expect(withGoal.memberDayCount, original.memberDayCount);
  });
}
