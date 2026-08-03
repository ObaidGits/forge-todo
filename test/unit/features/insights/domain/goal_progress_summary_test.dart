import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';

/// The derived goal-progress summary is explainable and reproducible
/// (R-INSIGHT-006, R-INSIGHT-002): every weight is validated nonnegative and a
/// null value is an honest no-data state, never a computed 0%.
void main() {
  InsightPeriod period() => InsightPeriod.weekly(
    LocalDate(2024, 6, 5),
    timezoneId: 'UTC',
    rangeStartUtc: 0,
    rangeEndUtc: 10,
  );

  group('GoalProgressEntry', () {
    test('carries a derived value and transparent weights', () {
      final GoalProgressEntry entry = GoalProgressEntry(
        goalId: 'g-1',
        title: 'Ship v1',
        value: 0.5,
        eligibleWeight: 4,
        completedWeight: 2,
        eligibleTopicCount: 2,
      );
      expect(entry.value, 0.5);
      expect(entry.hasData, isTrue);
    });

    test('a null value is a no-data state', () {
      final GoalProgressEntry entry = GoalProgressEntry(
        goalId: 'g-1',
        title: 'Ship v1',
        value: null,
        eligibleWeight: 0,
        completedWeight: 0,
        eligibleTopicCount: 0,
      );
      expect(entry.hasData, isFalse);
    });

    test('rejects negative weights', () {
      expect(
        () => GoalProgressEntry(
          goalId: 'g-1',
          title: 'Ship v1',
          value: null,
          eligibleWeight: -1,
          completedWeight: 0,
          eligibleTopicCount: 0,
        ),
        throwsFormatException,
      );
    });
  });

  group('GoalProgressSummary', () {
    test('rejects negative weights', () {
      expect(
        () => GoalProgressSummary(
          period: period(),
          lifeAreaId: null,
          value: null,
          eligibleWeight: -1,
          completedWeight: 0,
          contributingGoalCount: 0,
          eligibleTopicCount: 0,
          metricPolicyNumber: 1,
          sourceWatermarkCommitSeq: 0,
          goals: const <GoalProgressEntry>[],
        ),
        throwsFormatException,
      );
    });

    test('empty is an honest no-data summary', () {
      final GoalProgressSummary summary = GoalProgressSummary.empty(period());
      expect(summary.hasData, isFalse);
      expect(summary.value, isNull);
      expect(summary.contributingGoalCount, 0);
      expect(summary.goals, isEmpty);
      expect(summary.metricPolicyNumber, MetricPolicyV1.number);
      expect(summary.metricPolicyVersion, 'metric-policy-v1');
    });

    test('exposes the shared transparent formula and an unmodifiable list', () {
      final GoalProgressSummary summary = GoalProgressSummary(
        period: period(),
        lifeAreaId: 'area-1',
        value: 0.5,
        eligibleWeight: 4,
        completedWeight: 2,
        contributingGoalCount: 1,
        eligibleTopicCount: 2,
        metricPolicyNumber: 1,
        sourceWatermarkCommitSeq: 9,
        goals: <GoalProgressEntry>[
          GoalProgressEntry(
            goalId: 'g-1',
            title: 'Ship v1',
            value: 0.5,
            eligibleWeight: 4,
            completedWeight: 2,
            eligibleTopicCount: 2,
          ),
        ],
      );
      expect(summary.hasData, isTrue);
      expect(
        GoalProgressSummary.formula,
        'completed_eligible_topic_weight / eligible_topic_weight',
      );
      expect(
        () => summary.goals.add(
          GoalProgressEntry(
            goalId: 'g-2',
            title: 'x',
            value: null,
            eligibleWeight: 0,
            completedWeight: 0,
            eligibleTopicCount: 0,
          ),
        ),
        throwsUnsupportedError,
      );
    });
  });
}
