import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';

/// One goal's derived progress contribution to the Dashboard (R-INSIGHT-006).
///
/// Every entry is derived purely from the user's own roadmap topics through the
/// shared [GoalProgressPolicy.derived] formula, so it is explainable and never
/// an opaque score (R-INSIGHT-006). [value] is the completed-over-eligible
/// topic-weight fraction in `0..1`, or null when the goal has no eligible topic
/// weight — rendered as "no data", never a misleading 0% (R-INSIGHT-002).
final class GoalProgressEntry {
  GoalProgressEntry({
    required this.goalId,
    required this.title,
    required this.value,
    required this.eligibleWeight,
    required this.completedWeight,
    required this.eligibleTopicCount,
  }) {
    if (eligibleWeight < 0 || completedWeight < 0) {
      throw const FormatException('Goal progress weights must be nonnegative.');
    }
    if (completedWeight > eligibleWeight) {
      throw FormatException(
        'Completed weight ($completedWeight) exceeds eligible '
        '($eligibleWeight).',
      );
    }
    if (eligibleTopicCount < 0) {
      throw const FormatException('Eligible topic count must be nonnegative.');
    }
  }

  /// The owning goal's opaque id.
  final String goalId;

  /// The goal's display title.
  final String title;

  /// The derived fraction in `0..1`, or null when no eligible topic weight
  /// exists (a no-data state, never 0%, R-INSIGHT-002).
  final double? value;

  /// The sum of the goal's eligible roadmap-topic weights.
  final num eligibleWeight;

  /// The sum of the goal's completed eligible roadmap-topic weights.
  final num completedWeight;

  /// The number of eligible contributing topics.
  final int eligibleTopicCount;

  /// Whether this goal has a computable derived progress value.
  bool get hasData => value != null;
}

/// The derived, reproducible goal-progress summary shown on the Dashboard for a
/// selected period (R-INSIGHT-006, R-INSIGHT-002, R-INSIGHT-004).
///
/// The overall [value] is the aggregate completed-over-eligible topic weight
/// across every contributing goal, computed solely from the user's own records
/// through the pure [GoalProgressPolicy.derived] formula — there is no
/// composite/opaque productivity score (R-INSIGHT-006). It is null exactly when
/// there is no eligible topic weight at all, a no-data state that must never
/// render as 0% (R-INSIGHT-002). The summary is stamped with the displayed
/// [metricPolicyNumber] and the [sourceWatermarkCommitSeq] it was reproduced
/// from, so a recompute for the same period and metric-policy version at the
/// same watermark yields the identical value (R-INSIGHT-004).
final class GoalProgressSummary {
  GoalProgressSummary({
    required this.period,
    required this.lifeAreaId,
    required this.value,
    required this.eligibleWeight,
    required this.completedWeight,
    required this.contributingGoalCount,
    required this.eligibleTopicCount,
    required this.metricPolicyNumber,
    required this.sourceWatermarkCommitSeq,
    required List<GoalProgressEntry> goals,
  }) : goals = List<GoalProgressEntry>.unmodifiable(goals) {
    if (eligibleWeight < 0 || completedWeight < 0) {
      throw const FormatException('Goal progress weights must be nonnegative.');
    }
    if (completedWeight > eligibleWeight) {
      throw FormatException(
        'Completed weight ($completedWeight) exceeds eligible '
        '($eligibleWeight).',
      );
    }
    if (contributingGoalCount < 0 || eligibleTopicCount < 0) {
      throw const FormatException('Goal/topic counts must be nonnegative.');
    }
  }

  /// A summary for a period with no goal data: no computable value and no
  /// contributing goals. Value is null ("no data", never 0%, R-INSIGHT-002).
  factory GoalProgressSummary.empty(
    InsightPeriod period, {
    String? lifeAreaId,
  }) => GoalProgressSummary(
    period: period,
    lifeAreaId: lifeAreaId,
    value: null,
    eligibleWeight: 0,
    completedWeight: 0,
    contributingGoalCount: 0,
    eligibleTopicCount: 0,
    metricPolicyNumber: MetricPolicyV1.number,
    sourceWatermarkCommitSeq: 0,
    goals: const <GoalProgressEntry>[],
  );

  /// The period the summary is labeled with.
  final InsightPeriod period;

  /// The applied Life Area filter, or null when unscoped.
  final String? lifeAreaId;

  /// The aggregate derived fraction in `0..1`, or null when there is no
  /// eligible topic weight across any goal (no-data, never 0%, R-INSIGHT-002).
  final double? value;

  /// The aggregate eligible topic weight across all contributing goals.
  final num eligibleWeight;

  /// The aggregate completed eligible topic weight across all contributing
  /// goals; the transparent numerator of [value] (R-INSIGHT-006).
  final num completedWeight;

  /// How many goals contributed at least one eligible topic.
  final int contributingGoalCount;

  /// The total number of eligible contributing topics across all goals.
  final int eligibleTopicCount;

  /// The numeric metric-policy version the value is displayed under.
  final int metricPolicyNumber;

  /// The reproduction watermark: the maximum source commit sequence across the
  /// contributing goal/roadmap records (R-INSIGHT-004).
  final int sourceWatermarkCommitSeq;

  /// The per-goal derived contributions, in stable order.
  final List<GoalProgressEntry> goals;

  /// The transparent, reproducible formula shared by every derived value. This
  /// mirrors the goals feature's `GoalProgressPolicy.derivedFormula`; it is
  /// duplicated as a literal so the insights domain stays decoupled from the
  /// goals domain (cross-feature domain imports are not permitted).
  static const String formula =
      'completed_eligible_topic_weight / eligible_topic_weight';

  /// The displayed metric-policy version label, e.g. `metric-policy-v1`.
  String get metricPolicyVersion => MetricPolicyV1.label(metricPolicyNumber);

  /// Whether an aggregate progress value is computable. A false value means
  /// "no data", not a computed 0% (R-INSIGHT-002).
  bool get hasData => value != null;
}
