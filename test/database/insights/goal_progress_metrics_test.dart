import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/features/goals/application/goal_progress_read_service.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';
import 'package:forge/features/goals/infrastructure/goal_read_repository.dart';
import 'package:forge/features/goals/infrastructure/roadmap_read_repository.dart';
import 'package:forge/features/insights/application/goal_progress_metrics_service.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/infrastructure/drift_aggregate_cache_store.dart';

import '../goals/roadmap_test_support.dart';

/// Database tests for the Dashboard's derived goal-progress metrics service
/// (task 14.10; R-INSIGHT-006, R-INSIGHT-002, R-INSIGHT-004).
///
/// The service is exercised over a real encrypted-schema Drift store through
/// the production goal/roadmap read repositories and the real
/// `aggregate_cache`, so it proves the true composition path: goal progress is
/// derived only from the user's own roadmap topics under the shared derived
/// policy (never an opaque composite score), a window with no eligible topic
/// weight yields a no-data value rather than 0%, and a value is reproducible
/// from its source watermark and recomputed deterministically when a
/// contributing record changes.
void main() {
  late RoadmapHarness h;
  late GoalProgressMetricsService service;
  late DriftAggregateCacheStore cache;

  setUp(() async {
    h = await RoadmapHarness.open();
    cache = DriftAggregateCacheStore(h.db);
    service = GoalProgressMetricsService(
      progress: GoalProgressReadService(
        goals: GoalReadRepository(h.db),
        roadmaps: RoadmapReadRepository(h.db),
      ),
      cache: cache,
      clock: h.clock,
    );
  });

  tearDown(() async {
    await h.close();
  });

  InsightPeriod weekly() {
    final DateTime now = h.clock.utcNow();
    return InsightPeriod.weekly(
      LocalDate(now.year, now.month, now.day),
      timezoneId: h.clock.timezoneId(),
      rangeStartUtc: 0,
      rangeEndUtc: 1,
    );
  }

  test(
    'given goals with roadmap topics '
    'then aggregate progress is derived completed/eligible topic weight',
    () async {
      // Goal A: two eligible topics weighted 2 and 2; one completed → 2/4.
      final String goalA = await h.createGoal(title: 'A', seed: 'ga');
      final String roadmapA = await h.createRoadmap(goalA, seed: 'ra');
      final String sectionA = await h.addSection(roadmapA, seed: 'sa');
      final String a1 = await h.addTopic(
        sectionA,
        title: 'A1',
        weight: 2,
        seed: 'a1',
      );
      await h.addTopic(sectionA, title: 'A2', weight: 2, seed: 'a2');
      await h.setTopicStatus(a1, RoadmapTopicStatus.completed, seed: 'a1c');

      // Goal B: one eligible topic weighted 1, completed → 1/1.
      final String goalB = await h.createGoal(title: 'B', seed: 'gb');
      final String roadmapB = await h.createRoadmap(goalB, seed: 'rb');
      final String sectionB = await h.addSection(roadmapB, seed: 'sb');
      final String b1 = await h.addTopic(
        sectionB,
        title: 'B1',
        weight: 1,
        seed: 'b1',
      );
      await h.setTopicStatus(b1, RoadmapTopicStatus.completed, seed: 'b1c');

      // Goal C: no roadmap at all → contributes nothing (R-GOAL-004).
      await h.createGoal(title: 'C', seed: 'gc');

      final GoalProgressSummary summary = await service.goalProgress(
        h.profileId,
        weekly(),
        lifeAreaId: h.lifeAreaId,
      );

      // Aggregate: completed 3 over eligible 5 (never a composite score).
      expect(summary.completedWeight, 3);
      expect(summary.eligibleWeight, 5);
      expect(summary.value, closeTo(0.6, 1e-9));
      expect(summary.contributingGoalCount, 2);
      expect(summary.eligibleTopicCount, 3);
      expect(summary.metricPolicyVersion, MetricPolicyV1.version);

      // Per-goal contributions are explainable, no goal without eligible
      // topics (C) appears.
      final Map<String, GoalProgressEntry> byTitle =
          <String, GoalProgressEntry>{
            for (final GoalProgressEntry e in summary.goals) e.title: e,
          };
      expect(byTitle.keys, unorderedEquals(<String>['A', 'B']));
      expect(byTitle['A']!.value, closeTo(0.5, 1e-9));
      expect(byTitle['B']!.value, closeTo(1.0, 1e-9));
    },
  );

  test('given goals without eligible topic weight '
      'then the summary is no-data (null value), never 0%', () async {
    // A goal that exists but whose roadmap has only an empty section: no
    // eligible topic weight anywhere.
    final String goal = await h.createGoal(title: 'Empty', seed: 'g');
    final String roadmap = await h.createRoadmap(goal, seed: 'r');
    await h.addSection(roadmap, seed: 's');

    final GoalProgressSummary summary = await service.goalProgress(
      h.profileId,
      weekly(),
      lifeAreaId: h.lifeAreaId,
    );

    expect(summary.value, isNull, reason: 'no-data must not render as 0%');
    expect(summary.hasData, isFalse);
    expect(summary.eligibleWeight, 0);
    expect(summary.contributingGoalCount, 0);
    expect(summary.goals, isEmpty);
  });

  test('given no goals at all '
      'then an empty no-data summary is returned', () async {
    final GoalProgressSummary summary = await service.goalProgress(
      h.profileId,
      weekly(),
      lifeAreaId: h.lifeAreaId,
    );

    expect(summary.value, isNull);
    expect(summary.eligibleTopicCount, 0);
    expect(summary.goals, isEmpty);
  });

  test(
    'given a repeated compute at the same watermark '
    'then the value is reproduced from a single durable cache entry',
    () async {
      final String goal = await h.createGoal(title: 'A', seed: 'ga');
      final String roadmap = await h.createRoadmap(goal, seed: 'ra');
      final String section = await h.addSection(roadmap, seed: 'sa');
      final String t1 = await h.addTopic(
        section,
        title: 'T1',
        weight: 1,
        seed: 't1',
      );
      await h.addTopic(section, title: 'T2', weight: 1, seed: 't2');
      await h.setTopicStatus(t1, RoadmapTopicStatus.completed, seed: 't1c');

      final GoalProgressSummary first = await service.goalProgress(
        h.profileId,
        weekly(),
        lifeAreaId: h.lifeAreaId,
      );
      final int cachedRows = await h.scalar(
        'SELECT COUNT(*) FROM aggregate_cache',
      );
      expect(cachedRows, 1);

      final GoalProgressSummary second = await service.goalProgress(
        h.profileId,
        weekly(),
        lifeAreaId: h.lifeAreaId,
      );

      // Deterministic reproduction from the same watermark (R-INSIGHT-004).
      expect(second.value, first.value);
      expect(second.completedWeight, first.completedWeight);
      expect(second.eligibleWeight, first.eligibleWeight);
      expect(second.sourceWatermarkCommitSeq, first.sourceWatermarkCommitSeq);
    },
  );

  test('given a contributing topic changes '
      'then the watermark advances and the value is recomputed', () async {
    final String goal = await h.createGoal(title: 'A', seed: 'ga');
    final String roadmap = await h.createRoadmap(goal, seed: 'ra');
    final String section = await h.addSection(roadmap, seed: 'sa');
    final String t1 = await h.addTopic(
      section,
      title: 'T1',
      weight: 1,
      seed: 't1',
    );
    final String t2 = await h.addTopic(
      section,
      title: 'T2',
      weight: 1,
      seed: 't2',
    );
    await h.setTopicStatus(t1, RoadmapTopicStatus.completed, seed: 't1c');

    final GoalProgressSummary before = await service.goalProgress(
      h.profileId,
      weekly(),
      lifeAreaId: h.lifeAreaId,
    );
    expect(before.value, closeTo(0.5, 1e-9));

    // Complete the second topic; advance the clock so the source watermark
    // strictly advances.
    h.clock.advance(const Duration(minutes: 1));
    await h.setTopicStatus(t2, RoadmapTopicStatus.completed, seed: 't2c');

    final GoalProgressSummary after = await service.goalProgress(
      h.profileId,
      weekly(),
      lifeAreaId: h.lifeAreaId,
    );

    expect(
      after.sourceWatermarkCommitSeq,
      greaterThan(before.sourceWatermarkCommitSeq),
    );
    expect(after.value, closeTo(1.0, 1e-9));
    expect(after.completedWeight, 2);
  });
}
