import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/goal_status.dart';

/// Goal aggregate construction, validation, and copyWith semantics
/// (R-GOAL-001, R-GOAL-002, R-GOAL-004, R-GOAL-007).
void main() {
  Goal manualGoal() => Goal(
    id: GoalId('goal-1'),
    profileId: ProfileId('prof-1'),
    lifeAreaId: LifeAreaId('area-1'),
    title: 'Ship v1',
    outcomeMd: 'A shipped product.',
    status: GoalStatus.active,
    progressMode: GoalProgressMode.manual,
    manualProgress: 0.25,
    rank: GoalRank.initial,
    createdAtUtc: 1000,
    updatedAtUtc: 2000,
  );

  group('construction validation', () {
    test('rejects an empty title', () {
      expect(
        () => Goal(
          id: GoalId('goal-1'),
          profileId: ProfileId('prof-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: '   ',
          outcomeMd: '',
          status: GoalStatus.active,
          progressMode: GoalProgressMode.derived,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects a non-ISO target date', () {
      expect(
        () => Goal(
          id: GoalId('goal-1'),
          profileId: ProfileId('prof-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: 'T',
          outcomeMd: '',
          status: GoalStatus.active,
          progressMode: GoalProgressMode.derived,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
          targetDate: '2024/01/01',
        ),
        throwsFormatException,
      );
    });

    test('rejects a manual progress value outside 0..1', () {
      expect(
        () => Goal(
          id: GoalId('goal-1'),
          profileId: ProfileId('prof-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: 'T',
          outcomeMd: '',
          status: GoalStatus.active,
          progressMode: GoalProgressMode.manual,
          manualProgress: 1.5,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('requires a value for manual progress mode', () {
      expect(
        () => Goal(
          id: GoalId('goal-1'),
          profileId: ProfileId('prof-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: 'T',
          outcomeMd: '',
          status: GoalStatus.active,
          progressMode: GoalProgressMode.manual,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('forbids a value for derived progress mode', () {
      expect(
        () => Goal(
          id: GoalId('goal-1'),
          profileId: ProfileId('prof-1'),
          lifeAreaId: LifeAreaId('area-1'),
          title: 'T',
          outcomeMd: '',
          status: GoalStatus.active,
          progressMode: GoalProgressMode.derived,
          manualProgress: 0.5,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });
  });

  group('derived getters', () {
    test('expose archival and deletion flags', () {
      final Goal goal = manualGoal();
      expect(goal.isArchived, isFalse);
      expect(goal.isDeleted, isFalse);

      final Goal archived = goal.copyWith(archivedAtUtc: 42, deletedAtUtc: 7);
      expect(archived.isArchived, isTrue);
      expect(archived.isDeleted, isTrue);
    });

    test('project the manual progress surface', () {
      final GoalProgress surface = manualGoal().manualProgressSurface;
      expect(surface.mode, GoalProgressMode.manual);
      expect(surface.value, 0.25);
    });
  });

  group('copyWith', () {
    test('updates every scalar field and keeps identity fields', () {
      final Goal goal = manualGoal();
      final Goal updated = goal.copyWith(
        title: 'New title',
        outcomeMd: 'New outcome',
        status: GoalStatus.onHold,
        progressMode: GoalProgressMode.manual,
        manualProgress: 0.9,
        rank: GoalRank.parse('z'),
        lifeAreaId: LifeAreaId('area-2'),
        revision: 5,
        updatedAtUtc: 9999,
      );
      expect(updated.title, 'New title');
      expect(updated.outcomeMd, 'New outcome');
      expect(updated.status, GoalStatus.onHold);
      expect(updated.manualProgress, 0.9);
      expect(updated.rank, GoalRank.parse('z'));
      expect(updated.lifeAreaId, LifeAreaId('area-2'));
      expect(updated.revision, 5);
      expect(updated.updatedAtUtc, 9999);
      // Identity fields are preserved.
      expect(updated.id, goal.id);
      expect(updated.profileId, goal.profileId);
      expect(updated.createdAtUtc, goal.createdAtUtc);
    });

    test('leaves clearable fields unchanged by default', () {
      final Goal goal = manualGoal().copyWith(
        targetDate: '2024-06-01',
        noteId: NoteId('note-1'),
      );
      final Goal same = goal.copyWith(title: 'renamed');
      expect(same.targetDate, '2024-06-01');
      expect(same.noteId, NoteId('note-1'));
    });

    test('clears clearable fields when passed null', () {
      final Goal goal = manualGoal().copyWith(
        targetDate: '2024-06-01',
        noteId: NoteId('note-1'),
        archivedAtUtc: 5,
        deletedAtUtc: 6,
      );
      final Goal cleared = goal.copyWith(
        targetDate: null,
        noteId: null,
        archivedAtUtc: null,
        deletedAtUtc: null,
      );
      expect(cleared.targetDate, isNull);
      expect(cleared.noteId, isNull);
      expect(cleared.archivedAtUtc, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(Goal.unchanged, isNotNull);
    });
  });
}
