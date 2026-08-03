import 'package:forge/core/domain/id.dart';

/// A derived per-goal progress contribution for cross-feature read consumers
/// (the Insights Dashboard, R-INSIGHT-006).
///
/// It is computed from the user's own roadmap topics under the goals feature's
/// pure derived-progress policy, so a value here never diverges from the
/// goal-detail surface (R-GOAL-004). It is presentation-safe: it carries only
/// the goal's opaque id, its display title, and the transparent
/// completed/eligible topic-weight numbers — never a goal or roadmap entity —
/// so a consumer composes it without importing the goals domain.
final class GoalDerivedProgress {
  const GoalDerivedProgress({
    required this.goalId,
    required this.title,
    required this.eligibleWeight,
    required this.completedWeight,
    required this.eligibleTopicCount,
    required this.sourceCommitSeq,
  });

  /// The owning goal's opaque id.
  final String goalId;

  /// The goal's display title.
  final String title;

  /// The sum of the goal's eligible roadmap-topic weights.
  final num eligibleWeight;

  /// The sum of the goal's completed eligible roadmap-topic weights.
  final num completedWeight;

  /// The number of eligible contributing topics (always at least one; a goal
  /// with no eligible topics is omitted, never surfaced as a 0% contribution).
  final int eligibleTopicCount;

  /// The maximum source `updated_at` watermark across this goal and its
  /// roadmap/topics, for reproducible aggregate caching (R-INSIGHT-004).
  final int sourceCommitSeq;
}

/// The derived goal-progress read result: the contributing per-goal entries and
/// the overall reproduction watermark.
///
/// The watermark is the maximum source `updated_at` across **all** active
/// goals/roadmaps/topics (not only the contributing ones), so a change to any
/// active goal advances it and supersedes a cached aggregate (R-INSIGHT-004).
final class GoalProgressReadResult {
  const GoalProgressReadResult({
    required this.goals,
    required this.sourceWatermarkCommitSeq,
  });

  /// The contributing per-goal derived progress entries, in a stable order.
  final List<GoalDerivedProgress> goals;

  /// The maximum source watermark across all active goal/roadmap/topic records.
  final int sourceWatermarkCommitSeq;
}

/// The exported goals application contract that surfaces derived per-goal
/// progress for cross-feature read consumers (R-INSIGHT-006).
///
/// The Insights Dashboard composes this contract only — never the goals
/// feature's domain repositories or its progress policy directly (design.md
/// §4). It is a pure read: surfacing it never mutates any goal or roadmap row.
abstract interface class GoalProgressReadContract {
  /// The derived progress of every active goal for [profileId], optionally
  /// scoped to [lifeAreaId], computed from the user's own roadmap topics.
  Future<GoalProgressReadResult> activeGoalProgress(
    ProfileId profileId, {
    LifeAreaId? lifeAreaId,
  });
}
