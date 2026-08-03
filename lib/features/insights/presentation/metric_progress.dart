import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';
import 'package:forge/features/insights/presentation/goal_progress_table.dart';
import 'package:forge/features/insights/presentation/insight_labels.dart';

/// Pure mappers that turn Insights/Dashboard domain metrics into the shared
/// Foundry [ProgressViewState] explainable-metric contract (`UXR-FND-007`,
/// `UXR-SCR-008`).
///
/// Each produced state exposes the metric's **range**, **active filters**,
/// **formula/policy**, **numerator/denominator**, **exclusions**, and its
/// **no-data behavior**, and it never carries an opaque composite score. A
/// metric with a zero denominator resolves to [ProgressViewKind.noData] so the
/// ring never renders a misleading 0% (R-INSIGHT-002). These are Flutter-free
/// and directly unit-testable, mirroring the pattern the goals feature uses for
/// `goalProgressViewState`.
abstract final class MetricProgress {
  /// The inclusive "first – last · timezone" range a period covers.
  static String rangeText(InsightPeriod period) {
    final String first = period.dayKeys.first;
    final String last = period.dayKeys.last;
    return '$first – $last · ${period.timezoneId}';
  }

  /// The explainable state for a ratio metric (task completion / habit
  /// consistency) shown as a Foundry [ProgressView] module.
  static ProgressViewState ratio({
    required String label,
    required MetricRatio ratio,
    required PeriodInsight insight,
    required String formula,
    required InsightLabels labels,
  }) {
    final bool hasData = ratio.hasData;
    final double? value = ratio.ratio;
    final int? percent = hasData ? (value! * 100).round() : null;
    return ProgressViewState(
      label: label,
      kind: hasData ? ProgressViewKind.determinate : ProgressViewKind.noData,
      value: value,
      // Numerator/denominator (`UXR-FND-007`): the transparent counts, only
      // when there is eligible data so a no-data metric never shows 0/0.
      numerator: hasData ? ratio.numerator : null,
      denominator: hasData ? ratio.denominator : null,
      valueLabel: hasData ? '$percent%' : null,
      rangeLabel: '${labels.rangeLabelPrefix}: ${rangeText(insight.period)}',
      filtersLabel:
          '${labels.filterLabelPrefix}: ${labels.filterValue(insight.lifeAreaId)} · '
          '${insight.metricPolicyVersion}',
      formulaLabel: formula,
      exclusionsLabel: labels.pausedSkippedNote,
      // The no-data behavior is stated on every metric (`UXR-FND-007`). When
      // there is data it is the descriptive fact sentence; in the no-data state
      // the same field is the ring's concise placeholder message, so it stays
      // short enough not to crowd the metric facts.
      noDataLabel: hasData ? labels.noDataBehavior : labels.noData,
      detailLabel: labels.detailLabel,
    );
  }

  /// The explainable state for the aggregate derived goal-progress metric shown
  /// as a Foundry [ProgressView] module on the Dashboard (R-INSIGHT-006).
  static ProgressViewState goalSummary({
    required GoalProgressSummary summary,
    required GoalProgressLabels labels,
  }) {
    final bool hasData = summary.hasData;
    final double? value = summary.value;
    final int? percent = hasData ? (value! * 100).round() : null;
    return ProgressViewState(
      label: labels.title,
      kind: hasData ? ProgressViewKind.determinate : ProgressViewKind.noData,
      value: value,
      numerator: hasData ? summary.completedWeight : null,
      denominator: hasData ? summary.eligibleWeight : null,
      valueLabel: hasData ? '$percent%' : null,
      rangeLabel: '${labels.rangeLabelPrefix}: ${rangeText(summary.period)}',
      filtersLabel:
          '${labels.filterLabelPrefix}: ${labels.filterValue(summary.lifeAreaId)} · '
          '${summary.metricPolicyVersion}',
      formulaLabel: labels.formulaNote,
      exclusionsLabel: labels.exclusionsNote,
      // See [ratio]: the descriptive no-data behavior when there is data, the
      // concise placeholder when there is not.
      noDataLabel: hasData ? labels.noGoalData : labels.noData,
      detailLabel: labels.detailLabel,
    );
  }
}
