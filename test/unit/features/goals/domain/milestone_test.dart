import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/milestone.dart';

/// Milestone aggregate construction, validation, and copyWith semantics
/// (R-GOAL-002, R-GOAL-006).
void main() {
  Milestone milestone() => Milestone(
    id: MilestoneId('ms-1'),
    profileId: ProfileId('prof-1'),
    goalId: GoalId('goal-1'),
    title: 'Beta cut',
    rank: GoalRank.initial,
    createdAtUtc: 100,
    updatedAtUtc: 200,
  );

  group('construction validation', () {
    test('rejects an empty title', () {
      expect(
        () => Milestone(
          id: MilestoneId('ms-1'),
          profileId: ProfileId('prof-1'),
          goalId: GoalId('goal-1'),
          title: '   ',
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects a non-ISO target date', () {
      expect(
        () => Milestone(
          id: MilestoneId('ms-1'),
          profileId: ProfileId('prof-1'),
          goalId: GoalId('goal-1'),
          title: 'T',
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
          targetDate: '01-01-2024',
        ),
        throwsFormatException,
      );
    });
  });

  test('completion and deletion flags reflect their instants', () {
    expect(milestone().isCompleted, isFalse);
    expect(milestone().isDeleted, isFalse);
    final Milestone done = milestone().copyWith(
      completedAtUtc: 5,
      deletedAtUtc: 6,
    );
    expect(done.isCompleted, isTrue);
    expect(done.isDeleted, isTrue);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final Milestone base = milestone();
      final Milestone updated = base.copyWith(
        title: 'Renamed',
        rank: GoalRank.parse('z'),
        revision: 4,
        updatedAtUtc: 777,
      );
      expect(updated.title, 'Renamed');
      expect(updated.rank, GoalRank.parse('z'));
      expect(updated.revision, 4);
      expect(updated.updatedAtUtc, 777);
      expect(updated.id, base.id);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('leaves clearable fields unchanged by default', () {
      final Milestone base = milestone().copyWith(
        targetDate: '2025-02-02',
        completedAtUtc: 3,
        deletedAtUtc: 4,
      );
      final Milestone same = base.copyWith(title: 'x');
      expect(same.targetDate, '2025-02-02');
      expect(same.completedAtUtc, 3);
      expect(same.deletedAtUtc, 4);
    });

    test('clears clearable fields when passed null', () {
      final Milestone base = milestone().copyWith(
        targetDate: '2025-02-02',
        completedAtUtc: 3,
        deletedAtUtc: 4,
      );
      final Milestone cleared = base.copyWith(
        targetDate: null,
        completedAtUtc: null,
        deletedAtUtc: null,
      );
      expect(cleared.targetDate, isNull);
      expect(cleared.completedAtUtc, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(Milestone.unchanged, isNotNull);
    });
  });
}
