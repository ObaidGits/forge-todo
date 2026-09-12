import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';
import 'package:forge/features/insights/presentation/goal_progress_table.dart';
import 'package:forge/features/insights/presentation/insight_labels.dart';
import 'package:forge/features/insights/presentation/metric_progress.dart';

/// Unit tests for the pure explainable-metric mapper (`UXR-FND-007`,
/// `UXR-SCR-008`).
///
/// Every produced [ProgressViewState] must expose the metric's range, active
/// filters, formula/policy, numerator/denominator, exclusions, and no-data
/// behavior, and it must resolve a zero-denominator metric to the no-data state
/// rather than a misleading 0% (R-INSIGHT-002). No opaque composite score is
/// ever introduced (R-INSIGHT-005, R-INSIGHT-006).
void main() {
  const InsightLabels labels = InsightLabels.en;

  InsightPeriod period() => InsightPeriod.weekly(
    LocalDate(2024, 6, 3),
    timezoneId: 'UTC',
    rangeStartUtc: 0,
    rangeEndUtc: 10,
  );

  PeriodInsight insight({required MetricRatio task}) => PeriodInsight(
    period: period(),
    lifeAreaId: 'area-1',
    taskCompletion: task,
    missedCount: 0,
    carriedCount: 0,
    habitConsistency: const MetricRatio.empty(),
    combinedFocusStudySeconds: 0,
    focusStudyOverlapSeconds: 0,
    metricPolicyNumber: 1,
    sourceWatermarkCommitSeq: 1,
    closedDayCount: 3,
    memberDayCount: 7,
  );

  group(
    'MetricProgress.ratio exposes every explainable fact (UXR-FND-007)',
    () {
      test('a determinate ratio exposes value, num/denom, and every fact', () {
        final ProgressViewState state = MetricProgress.ratio(
          label: labels.taskCompletion,
          ratio: MetricRatio(numerator: 3, denominator: 4),
          insight: insight(task: MetricRatio(numerator: 3, denominator: 4)),
          formula: labels.taskCompletionFormula,
          labels: labels,
        );

        expect(state.kind, ProgressViewKind.determinate);
        expect(state.value, closeTo(0.75, 1e-9));
        expect(state.numerator, 3);
        expect(state.denominator, 4);
        expect(state.valueLabel, '75%');
        // Range + timezone.
        expect(state.rangeLabel, contains('2024-06-03 – 2024-06-09'));
        expect(state.rangeLabel, contains('UTC'));
        // Active filter + metric-policy version.
        // Scope, not identifier (see InsightLabels.filterValue).
        expect(state.filtersLabel, contains('one Life Area'));
        expect(state.filtersLabel, isNot(contains('area-1')));
        expect(state.filtersLabel, contains('metric-policy-v1'));
        // Formula, exclusions, no-data behavior, and a reachable detail.
        expect(state.formulaLabel, labels.taskCompletionFormula);
        expect(state.exclusionsLabel, labels.pausedSkippedNote);
        expect(state.noDataLabel, labels.noDataBehavior);
        expect(state.detailLabel, labels.detailLabel);
      });

      test('a zero-denominator ratio resolves to no-data, never 0%', () {
        final ProgressViewState state = MetricProgress.ratio(
          label: labels.habitConsistency,
          ratio: const MetricRatio.empty(),
          insight: insight(task: const MetricRatio.empty()),
          formula: labels.habitConsistencyFormula,
          labels: labels,
        );

        expect(state.kind, ProgressViewKind.noData);
        expect(state.value, isNull);
        expect(state.numerator, isNull);
        expect(state.denominator, isNull);
        expect(state.valueLabel, isNull);
        // In the no-data state the label is the concise placeholder; the
        // determinate state carries the full behavior sentence as a fact.
        expect(state.noDataLabel, labels.noData);
      });
    },
  );

  group('MetricProgress.goalSummary exposes explainable goal progress', () {
    GoalProgressSummary summary({
      double? value,
      num completed = 1,
      num eligible = 2,
    }) => GoalProgressSummary(
      period: period(),
      lifeAreaId: null,
      value: value,
      eligibleWeight: eligible,
      completedWeight: completed,
      contributingGoalCount: value == null ? 0 : 1,
      eligibleTopicCount: value == null ? 0 : 2,
      metricPolicyNumber: 1,
      sourceWatermarkCommitSeq: 1,
      goals: const <GoalProgressEntry>[],
    );

    test('a determinate aggregate exposes num/denom and every fact', () {
      final ProgressViewState state = MetricProgress.goalSummary(
        summary: summary(value: 0.5),
        labels: GoalProgressLabels.en,
      );

      expect(state.kind, ProgressViewKind.determinate);
      expect(state.value, closeTo(0.5, 1e-9));
      expect(state.numerator, 1);
      expect(state.denominator, 2);
      expect(state.valueLabel, '50%');
      expect(state.rangeLabel, contains('2024-06-03 – 2024-06-09'));
      expect(state.filtersLabel, contains('all Life Areas'));
      expect(state.filtersLabel, contains('metric-policy-v1'));
      expect(state.formulaLabel, GoalProgressLabels.en.formulaNote);
      expect(state.exclusionsLabel, GoalProgressLabels.en.exclusionsNote);
      expect(state.noDataLabel, GoalProgressLabels.en.noGoalData);
    });

    test('an aggregate with no eligible weight resolves to no-data', () {
      final ProgressViewState state = MetricProgress.goalSummary(
        summary: summary(value: null, completed: 0, eligible: 0),
        labels: GoalProgressLabels.en,
      );

      expect(state.kind, ProgressViewKind.noData);
      expect(state.value, isNull);
      expect(state.numerator, isNull);
      expect(state.denominator, isNull);
    });
  });
}
