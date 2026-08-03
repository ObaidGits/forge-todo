import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/roadmap.dart';
import 'package:forge/features/goals/domain/roadmap_status.dart';

/// Roadmap aggregate construction, validation, and copyWith semantics
/// (R-GOAL-001, R-GOAL-003).
void main() {
  Roadmap roadmap() => Roadmap(
    id: RoadmapId('rm-1'),
    profileId: ProfileId('prof-1'),
    goalId: GoalId('goal-1'),
    title: 'Launch plan',
    status: RoadmapStatus.active,
    createdAtUtc: 100,
    updatedAtUtc: 200,
  );

  group('construction validation', () {
    test('rejects an empty title', () {
      expect(
        () => Roadmap(
          id: RoadmapId('rm-1'),
          profileId: ProfileId('prof-1'),
          goalId: GoalId('goal-1'),
          title: '  ',
          status: RoadmapStatus.active,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects a non-ISO target date', () {
      expect(
        () => Roadmap(
          id: RoadmapId('rm-1'),
          profileId: ProfileId('prof-1'),
          goalId: GoalId('goal-1'),
          title: 'T',
          status: RoadmapStatus.active,
          createdAtUtc: 0,
          updatedAtUtc: 0,
          targetDate: 'not-a-date',
        ),
        throwsFormatException,
      );
    });

    test('accepts a valid ISO target date', () {
      final Roadmap r = roadmap().copyWith(targetDate: '2025-01-15');
      expect(r.targetDate, '2025-01-15');
    });
  });

  test('isDeleted reflects the deletion instant', () {
    expect(roadmap().isDeleted, isFalse);
    expect(roadmap().copyWith(deletedAtUtc: 9).isDeleted, isTrue);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final Roadmap base = roadmap();
      final Roadmap updated = base.copyWith(
        title: 'Renamed',
        status: RoadmapStatus.completed,
        revision: 3,
        updatedAtUtc: 555,
      );
      expect(updated.title, 'Renamed');
      expect(updated.status, RoadmapStatus.completed);
      expect(updated.revision, 3);
      expect(updated.updatedAtUtc, 555);
      expect(updated.id, base.id);
      expect(updated.goalId, base.goalId);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('leaves clearable fields unchanged by default', () {
      final Roadmap base = roadmap().copyWith(
        targetDate: '2025-01-15',
        deletedAtUtc: 3,
      );
      final Roadmap same = base.copyWith(title: 'x');
      expect(same.targetDate, '2025-01-15');
      expect(same.deletedAtUtc, 3);
    });

    test('clears clearable fields when passed null', () {
      final Roadmap base = roadmap().copyWith(
        targetDate: '2025-01-15',
        deletedAtUtc: 3,
      );
      final Roadmap cleared = base.copyWith(
        targetDate: null,
        deletedAtUtc: null,
      );
      expect(cleared.targetDate, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(Roadmap.unchanged, isNotNull);
    });
  });
}
