/// Wave 13 completion property suite — goal-progress reproducibility.
///
/// Exercises the pure derived-progress policy (R-GOAL-004, R-INSIGHT-004)
/// against the real domain code (no mocks). Derived goal progress is never
/// persisted as authoritative — it is recomputed from roadmap topics under a
/// versioned metric policy — so it must be perfectly reproducible and
/// transparent. Properties:
///
/// * **Reproducibility / determinism.** Recomputing over the same leaves — in
///   any order — yields the identical [GoalProgress] (value, counts, weights,
///   and the versioned formula string).
/// * **Transparency (no opaque score).** When there is data, `value` equals
///   `completedWeight / totalWeight` exactly and lies in `[0, 1]`; a zero
///   eligible total yields a null value ("no computable progress"), never a
///   fabricated 0%.
/// * **Eligibility + no double count.** Only eligible topics contribute, each
///   exactly once, so routing a set of topics through
///   [RoadmapProgressPolicy.forRoadmap] agrees with the shared
///   [GoalProgressPolicy.derived] over their projected leaves.
/// * **Manual clamp.** A manual value is clamped to `[0, 1]`; null stays "no
///   computable progress".
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/roadmap_progress.dart';
import 'package:forge/features/goals/domain/roadmap_topic.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-GOAL-PROGRESS-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

const List<RoadmapTopicStatus> _statuses = RoadmapTopicStatus.values;

GoalProgressLeaf _randomLeaf(Random rng) {
  final bool eligible = rng.nextInt(4) != 0; // ~75% eligible
  final bool completed = eligible && rng.nextBool();
  // Mix null (normalizes to 1), zero, and positive weights.
  final num? weight = switch (rng.nextInt(3)) {
    0 => null,
    1 => 0,
    _ => rng.nextInt(10) + rng.nextDouble(),
  };
  return GoalProgressLeaf(
    eligible: eligible,
    completed: completed,
    weight: weight,
  );
}

RoadmapTopic _randomTopic(Random rng, int i) {
  final RoadmapTopicStatus status = _statuses[rng.nextInt(_statuses.length)];
  final num? weight = switch (rng.nextInt(3)) {
    0 => null,
    1 => 0,
    _ => rng.nextInt(10) + rng.nextDouble(),
  };
  return RoadmapTopic(
    id: RoadmapTopicId('topic-$i'),
    profileId: ProfileId('p'),
    sectionId: RoadmapSectionId('section-1'),
    title: 'Topic $i',
    status: status,
    rank: GoalRank.initial,
    createdAtUtc: 0,
    updatedAtUtc: 0,
    weight: weight,
  );
}

void _expectSame(GoalProgress a, GoalProgress b, String why) {
  expect(a.mode, b.mode, reason: '$why mode');
  expect(a.value, b.value, reason: '$why value');
  expect(a.formula, b.formula, reason: '$why formula');
  expect(a.eligibleCount, b.eligibleCount, reason: '$why eligibleCount');
  expect(a.totalWeight, b.totalWeight, reason: '$why totalWeight');
  expect(a.completedWeight, b.completedWeight, reason: '$why completedWeight');
}

void main() {
  group('GoalProgressPolicy.derived reproducibility', () {
    testWithEvidence(
      _evidence('DERIVED-REPRODUCIBLE'),
      'derived progress is permutation-invariant, transparent, and lies in '
      '[0,1] across randomized leaf sets',
      () {
        for (int seed = 0; seed < 600; seed += 1) {
          final Random rng = Random(seed);
          final int n = rng.nextInt(12);
          final List<GoalProgressLeaf> leaves = <GoalProgressLeaf>[
            for (int i = 0; i < n; i += 1) _randomLeaf(rng),
          ];

          final GoalProgress a = GoalProgressPolicy.derived(leaves);
          // Reproducibility: recomputing over the same source is byte-for-byte
          // identical (the metric is reproducible under the versioned policy).
          _expectSame(
            a,
            GoalProgressPolicy.derived(leaves),
            'seed=$seed recompute',
          );

          // Order-independence: a shuffled recompute agrees on counts exactly
          // and on the weight sums/value within floating-point tolerance
          // (summation order is the only difference).
          final List<GoalProgressLeaf> shuffled = List<GoalProgressLeaf>.of(
            leaves,
          )..shuffle(rng);
          final GoalProgress b = GoalProgressPolicy.derived(shuffled);
          expect(b.eligibleCount, a.eligibleCount, reason: 'seed=$seed perm n');
          expect(
            b.totalWeight.toDouble(),
            closeTo(a.totalWeight.toDouble(), 1e-9),
            reason: 'seed=$seed perm total',
          );
          expect(
            b.completedWeight.toDouble(),
            closeTo(a.completedWeight.toDouble(), 1e-9),
            reason: 'seed=$seed perm completed',
          );
          if (a.value == null) {
            expect(b.value, isNull, reason: 'seed=$seed perm null value');
          } else {
            expect(
              b.value,
              closeTo(a.value!, 1e-9),
              reason: 'seed=$seed perm value',
            );
          }

          // The versioned metric policy formula is stable.
          expect(
            a.formula,
            GoalProgressPolicy.derivedFormula,
            reason: 'seed=$seed formula not the versioned constant',
          );
          expect(a.mode, GoalProgressMode.derived);

          // Independent oracle for the counts/weights.
          int eligible = 0;
          num total = 0;
          num completed = 0;
          for (final GoalProgressLeaf leaf in leaves) {
            if (!leaf.eligible) {
              continue;
            }
            eligible += 1;
            total += leaf.normalizedWeight;
            if (leaf.completed) {
              completed += leaf.normalizedWeight;
            }
          }
          expect(a.eligibleCount, eligible, reason: 'seed=$seed eligible');
          expect(a.totalWeight, total, reason: 'seed=$seed total');
          expect(a.completedWeight, completed, reason: 'seed=$seed completed');

          // Transparency: value is exactly completed/total, or null when the
          // eligible total is zero. Never a fabricated 0%.
          if (total == 0) {
            expect(a.value, isNull, reason: 'seed=$seed zero-total not null');
            expect(a.isComputable, isFalse);
          } else {
            expect(
              a.value,
              closeTo((completed / total).toDouble(), 1e-12),
              reason: 'seed=$seed value != completed/total',
            );
            expect(
              a.value! >= 0 && a.value! <= 1,
              isTrue,
              reason: 'seed=$seed value out of [0,1]',
            );
          }
        }
      },
    );
  });

  group('RoadmapProgressPolicy no-double-count equivalence', () {
    testWithEvidence(
      _evidence('ROADMAP-EQUIVALENCE'),
      'roadmap progress equals the shared derived policy over projected topic '
      'leaves (each topic counted once)',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final int n = rng.nextInt(12);
          final List<RoadmapTopic> topics = <RoadmapTopic>[
            for (int i = 0; i < n; i += 1) _randomTopic(rng, i),
          ];

          final GoalProgress roadmap = RoadmapProgressPolicy.forRoadmap(topics);
          final GoalProgress viaLeaves = GoalProgressPolicy.derived(
            topics.map((RoadmapTopic t) => t.toProgressLeaf()),
          );
          _expectSame(roadmap, viaLeaves, 'seed=$seed');

          // Eligible count matches the topics that are eligible — never more
          // (no milestone/checklist/link contributes independently).
          final int eligibleTopics = topics
              .where((RoadmapTopic t) => t.isEligible)
              .length;
          expect(
            roadmap.eligibleCount,
            eligibleTopics,
            reason: 'seed=$seed eligible count diverged (double count?)',
          );
        }
      },
    );
  });

  group('GoalProgressPolicy.manual clamp', () {
    testWithEvidence(
      _evidence('MANUAL-CLAMP'),
      'a manual value is clamped into [0,1]; null stays no-computable-progress',
      () {
        for (int seed = 0; seed < 400; seed += 1) {
          final Random rng = Random(seed);
          // Values across and beyond the range, plus null.
          final double? raw = rng.nextInt(6) == 0
              ? null
              : (rng.nextDouble() * 4) - 2; // [-2, 2)
          final GoalProgress p = GoalProgressPolicy.manual(raw);
          expect(p.mode, GoalProgressMode.manual);
          expect(p.formula, GoalProgressPolicy.manualFormula);
          if (raw == null) {
            expect(p.value, isNull, reason: 'seed=$seed null not preserved');
          } else {
            expect(
              p.value! >= 0 && p.value! <= 1,
              isTrue,
              reason: 'seed=$seed manual value not clamped',
            );
            expect(
              p.value,
              raw.clamp(0.0, 1.0),
              reason: 'seed=$seed clamp value wrong',
            );
          }
        }
      },
    );
  });
}
