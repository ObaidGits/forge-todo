import 'dart:math' as math;

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/application/goal_progress_contract.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_repository.dart';
import 'package:forge/features/goals/domain/roadmap.dart';
import 'package:forge/features/goals/domain/roadmap_progress.dart';
import 'package:forge/features/goals/domain/roadmap_repository.dart';
import 'package:forge/features/goals/domain/roadmap_topic.dart';

/// The goals-owned implementation of [GoalProgressReadContract] (R-INSIGHT-006,
/// R-GOAL-004).
///
/// It composes the goal/roadmap read repositories with the pure
/// [RoadmapProgressPolicy] — the identical policy the goal-detail surface uses
/// — so a goal's derived progress here can never diverge from its detail view.
/// Only roadmap topics are weighted leaves, so nothing can double-count or
/// produce an opaque composite score. A goal with no eligible topic weight is
/// omitted rather than surfaced as a misleading 0% (R-INSIGHT-002); the overall
/// watermark still accounts for every active goal so a change anywhere
/// invalidates a cached aggregate (R-INSIGHT-004).
final class GoalProgressReadService implements GoalProgressReadContract {
  const GoalProgressReadService({required this.goals, required this.roadmaps});

  final GoalRepository goals;
  final RoadmapRepository roadmaps;

  @override
  Future<GoalProgressReadResult> activeGoalProgress(
    ProfileId profileId, {
    LifeAreaId? lifeAreaId,
  }) async {
    // Active (non-archived, non-deleted) goals are the user's own records the
    // dashboard derives from. Archived/trashed goals never contribute.
    final List<Goal> activeGoals = await goals.view(
      profileId,
      GoalViewKind.active,
      lifeAreaId: lifeAreaId,
    );

    final List<GoalDerivedProgress> entries = <GoalDerivedProgress>[];
    int watermark = 0;

    for (final Goal goal in activeGoals) {
      int goalWatermark = goal.updatedAtUtc;
      watermark = math.max(watermark, goal.updatedAtUtc);
      final Roadmap? roadmap = await roadmaps.findByGoal(profileId, goal.id);
      if (roadmap == null) {
        // No roadmap means no derivable topic weight; the goal contributes
        // nothing to the derived aggregate (R-GOAL-004).
        continue;
      }
      goalWatermark = math.max(goalWatermark, roadmap.updatedAtUtc);
      watermark = math.max(watermark, roadmap.updatedAtUtc);
      final List<RoadmapTopic> topics = await roadmaps.topicsOfRoadmap(
        profileId,
        roadmap.id,
      );
      for (final RoadmapTopic topic in topics) {
        goalWatermark = math.max(goalWatermark, topic.updatedAtUtc);
        watermark = math.max(watermark, topic.updatedAtUtc);
      }
      // The identical pure policy the goal-detail surface uses, so the value
      // never diverges (R-GOAL-004, R-INSIGHT-006).
      final GoalProgress progress = RoadmapProgressPolicy.forRoadmap(topics);
      if (progress.eligibleCount == 0) {
        // A goal with no eligible topic weight is a no-data goal; it is omitted
        // rather than shown as a misleading 0% (R-INSIGHT-002).
        continue;
      }
      entries.add(
        GoalDerivedProgress(
          goalId: goal.id.value,
          title: goal.title,
          eligibleWeight: progress.totalWeight,
          completedWeight: progress.completedWeight,
          eligibleTopicCount: progress.eligibleCount,
          sourceCommitSeq: goalWatermark,
        ),
      );
    }

    return GoalProgressReadResult(
      goals: entries,
      sourceWatermarkCommitSeq: watermark,
    );
  }
}
