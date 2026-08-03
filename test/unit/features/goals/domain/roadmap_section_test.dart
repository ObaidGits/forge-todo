import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/roadmap_section.dart';

/// Roadmap section aggregate construction, validation, and copyWith semantics
/// (R-GOAL-003, R-GOAL-004).
void main() {
  RoadmapSection section() => RoadmapSection(
    id: RoadmapSectionId('sec-1'),
    profileId: ProfileId('prof-1'),
    roadmapId: RoadmapId('rm-1'),
    title: 'Discovery',
    rank: GoalRank.initial,
    createdAtUtc: 100,
    updatedAtUtc: 200,
  );

  test('rejects an empty title', () {
    expect(
      () => RoadmapSection(
        id: RoadmapSectionId('sec-1'),
        profileId: ProfileId('prof-1'),
        roadmapId: RoadmapId('rm-1'),
        title: '  ',
        rank: GoalRank.initial,
        createdAtUtc: 0,
        updatedAtUtc: 0,
      ),
      throwsFormatException,
    );
  });

  test('isDeleted reflects the deletion instant', () {
    expect(section().isDeleted, isFalse);
    expect(section().copyWith(deletedAtUtc: 9).isDeleted, isTrue);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final RoadmapSection base = section();
      final RoadmapSection updated = base.copyWith(
        title: 'Renamed',
        rank: GoalRank.parse('z'),
        revision: 7,
        updatedAtUtc: 888,
      );
      expect(updated.title, 'Renamed');
      expect(updated.rank, GoalRank.parse('z'));
      expect(updated.revision, 7);
      expect(updated.updatedAtUtc, 888);
      expect(updated.id, base.id);
      expect(updated.roadmapId, base.roadmapId);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('leaves the deletion instant unchanged by default', () {
      final RoadmapSection base = section().copyWith(deletedAtUtc: 3);
      expect(base.copyWith(title: 'x').deletedAtUtc, 3);
    });

    test('clears the deletion instant when passed null', () {
      final RoadmapSection base = section().copyWith(deletedAtUtc: 3);
      expect(base.copyWith(deletedAtUtc: null).deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(RoadmapSection.unchanged, isNotNull);
    });
  });
}
