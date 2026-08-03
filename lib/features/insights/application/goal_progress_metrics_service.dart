import 'dart:convert';

import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/application/goal_progress_contract.dart';
import 'package:forge/features/insights/domain/aggregate_cache_store.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';

/// Computes the Dashboard's derived goal-progress summary for a period from the
/// user's own goal/roadmap records (R-INSIGHT-006, R-INSIGHT-002,
/// R-INSIGHT-004).
///
/// The service composes only the exported goals [GoalProgressReadContract] —
/// it never reaches into the goals domain or re-implements the progress rule,
/// so a goal's derived progress here is identical to the goal-detail surface
/// (R-INSIGHT-006). Only roadmap topics are weighted leaves (enforced behind
/// the contract), so nothing can double-count or produce an opaque composite
/// score.
///
/// The summary is cached in the `aggregate_cache` table keyed by `(window,
/// policy-version, source-watermark)`, exactly like `PeriodInsightsService`:
/// the watermark is the maximum `updated_at_utc` across the contributing
/// goal/roadmap/topic records, so a cache hit is only honored when that
/// watermark still matches. When any contributing record changes the watermark
/// advances, the key changes, the old value is superseded, and the summary is
/// recomputed deterministically. A window with no eligible topic weight yields
/// a no-data summary (`value == null`), never 0% (R-INSIGHT-002).
final class GoalProgressMetricsService {
  const GoalProgressMetricsService({
    required this.progress,
    required this.cache,
    required this.clock,
  });

  final GoalProgressReadContract progress;
  final AggregateCacheStore cache;
  final Clock clock;

  /// The cache metric discriminator stored in `aggregate_cache.metric`.
  static const String _metric = 'goal_progress';

  /// The derived goal-progress summary for [period], optionally scoped to
  /// [lifeAreaId]. Computed solely from the user's own active goal/roadmap
  /// records; a goal contributes only through its roadmap topics (R-GOAL-004,
  /// R-INSIGHT-006).
  Future<GoalProgressSummary> goalProgress(
    ProfileId profileId,
    InsightPeriod period, {
    LifeAreaId? lifeAreaId,
  }) async {
    // Derived per-goal progress through the goals-owned contract; the goals
    // feature enforces that only its own roadmap topics are weighted leaves and
    // that the identical policy the goal-detail surface uses is applied.
    final GoalProgressReadResult derived = await progress.activeGoalProgress(
      profileId,
      lifeAreaId: lifeAreaId,
    );

    final List<GoalProgressEntry> entries = <GoalProgressEntry>[];
    num eligibleWeight = 0;
    num completedWeight = 0;
    int eligibleTopicCount = 0;
    final int watermark = derived.sourceWatermarkCommitSeq;

    for (final GoalDerivedProgress goal in derived.goals) {
      // A goal contributes only through its eligible roadmap-topic weight; a
      // zero eligible weight is a no-data goal (null value), never 0%
      // (R-INSIGHT-002).
      final double? value = goal.eligibleWeight == 0
          ? null
          : (goal.completedWeight / goal.eligibleWeight).toDouble();
      entries.add(
        GoalProgressEntry(
          goalId: goal.goalId,
          title: goal.title,
          value: value,
          eligibleWeight: goal.eligibleWeight,
          completedWeight: goal.completedWeight,
          eligibleTopicCount: goal.eligibleTopicCount,
        ),
      );
      eligibleWeight += goal.eligibleWeight;
      completedWeight += goal.completedWeight;
      eligibleTopicCount += goal.eligibleTopicCount;
    }

    // No contributing record at all: a wholly no-data summary that needs no
    // reproducible watermark and is not cached.
    if (watermark == 0 && entries.isEmpty) {
      return GoalProgressSummary.empty(period, lifeAreaId: lifeAreaId?.value);
    }

    const int policyNumber = MetricPolicyV1.number;
    final String rangeHash = '${period.kind.wire}:${period.periodKey}';
    final String filterHash = lifeAreaId?.value ?? '*';
    final String cacheKey =
        '$_metric|$rangeHash|$filterHash|v$policyNumber|w$watermark';

    final CachedAggregate? hit = await cache.read(
      profileId.value,
      cacheKey: cacheKey,
    );
    if (hit != null && hit.sourceCommitSeq == watermark) {
      // Deterministic reproduction from the same watermark (R-INSIGHT-004).
      return _GoalProgressCodec.decode(
        hit.value,
        period: period,
        lifeAreaId: lifeAreaId,
      );
    }

    final double? value = eligibleWeight == 0
        ? null
        : (completedWeight / eligibleWeight).toDouble();
    final GoalProgressSummary summary = GoalProgressSummary(
      period: period,
      lifeAreaId: lifeAreaId?.value,
      value: value,
      eligibleWeight: eligibleWeight,
      completedWeight: completedWeight,
      contributingGoalCount: entries.length,
      eligibleTopicCount: eligibleTopicCount,
      metricPolicyNumber: policyNumber,
      sourceWatermarkCommitSeq: watermark,
      goals: entries,
    );

    await cache.write(
      CachedAggregate(
        profileId: profileId.value,
        cacheKey: cacheKey,
        metric: _metric,
        rangeHash: rangeHash,
        filterHash: filterHash,
        policyVersion: policyNumber,
        sourceCommitSeq: watermark,
        value: _GoalProgressCodec.encode(summary),
        updatedAtUtc: clock.utcNow().microsecondsSinceEpoch,
      ),
    );
    return summary;
  }
}

/// Deterministic JSON serialization for a cached [GoalProgressSummary].
///
/// The period and filter are re-attached from the caller on decode (they are
/// part of the cache key, not the value), exactly like `PeriodInsightCodec`, so
/// the reproduced summary is identical to a fresh computation at the same
/// watermark.
abstract final class _GoalProgressCodec {
  static String encode(GoalProgressSummary summary) =>
      jsonEncode(<String, Object?>{
        'v': 1,
        'value': summary.value,
        'eligible_weight': summary.eligibleWeight,
        'completed_weight': summary.completedWeight,
        'goal_count': summary.contributingGoalCount,
        'topic_count': summary.eligibleTopicCount,
        'policy': summary.metricPolicyNumber,
        'watermark': summary.sourceWatermarkCommitSeq,
        'goals': <Object?>[
          for (final GoalProgressEntry e in summary.goals)
            <String, Object?>{
              'id': e.goalId,
              'title': e.title,
              'value': e.value,
              'ew': e.eligibleWeight,
              'cw': e.completedWeight,
              'tc': e.eligibleTopicCount,
            },
        ],
      });

  static GoalProgressSummary decode(
    String json, {
    required InsightPeriod period,
    required LifeAreaId? lifeAreaId,
  }) {
    final Object? raw = jsonDecode(json);
    if (raw is! Map<String, Object?>) {
      throw const FormatException('Malformed cached goal progress.');
    }
    final List<Object?> rawGoals =
        (raw['goals'] as List<Object?>?) ?? const <Object?>[];
    final List<GoalProgressEntry> goals = <GoalProgressEntry>[
      for (final Object? item in rawGoals)
        if (item is Map<String, Object?>)
          GoalProgressEntry(
            goalId: item['id']! as String,
            title: item['title']! as String,
            value: (item['value'] as num?)?.toDouble(),
            eligibleWeight: item['ew']! as num,
            completedWeight: item['cw']! as num,
            eligibleTopicCount: item['tc']! as int,
          ),
    ];
    return GoalProgressSummary(
      period: period,
      lifeAreaId: lifeAreaId?.value,
      value: (raw['value'] as num?)?.toDouble(),
      eligibleWeight: raw['eligible_weight']! as num,
      completedWeight: raw['completed_weight']! as num,
      contributingGoalCount: raw['goal_count']! as int,
      eligibleTopicCount: raw['topic_count']! as int,
      metricPolicyNumber: raw['policy']! as int,
      sourceWatermarkCommitSeq: raw['watermark']! as int,
      goals: goals,
    );
  }
}
