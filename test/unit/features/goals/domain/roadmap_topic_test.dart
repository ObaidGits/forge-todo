import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/roadmap_topic.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';

/// Roadmap topic aggregate construction, validation, progress-leaf projection,
/// and copyWith semantics (R-GOAL-003, R-GOAL-004).
void main() {
  RoadmapTopic topic({
    RoadmapTopicStatus status = RoadmapTopicStatus.open,
    num? weight,
    int? estimateSec,
  }) => RoadmapTopic(
    id: RoadmapTopicId('topic-1'),
    profileId: ProfileId('prof-1'),
    sectionId: RoadmapSectionId('sec-1'),
    title: 'Design API',
    status: status,
    rank: GoalRank.initial,
    createdAtUtc: 100,
    updatedAtUtc: 200,
    weight: weight,
    estimateSec: estimateSec,
  );

  group('construction validation', () {
    test('rejects an empty title', () {
      expect(
        () => RoadmapTopic(
          id: RoadmapTopicId('topic-1'),
          profileId: ProfileId('prof-1'),
          sectionId: RoadmapSectionId('sec-1'),
          title: '  ',
          status: RoadmapTopicStatus.open,
          rank: GoalRank.initial,
          createdAtUtc: 0,
          updatedAtUtc: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects a negative weight', () {
      expect(() => topic(weight: -1), throwsFormatException);
    });

    test('rejects a negative estimate', () {
      expect(() => topic(estimateSec: -1), throwsFormatException);
    });
  });

  group('eligibility and completion', () {
    test('an open live topic is eligible and not completed', () {
      final RoadmapTopic t = topic();
      expect(t.isEligible, isTrue);
      expect(t.isCompleted, isFalse);
    });

    test('a cancelled topic is ineligible', () {
      expect(topic(status: RoadmapTopicStatus.cancelled).isEligible, isFalse);
    });

    test('a deleted topic is ineligible', () {
      expect(topic().copyWith(deletedAtUtc: 1).isEligible, isFalse);
    });

    test('a completed topic reports completion', () {
      expect(topic(status: RoadmapTopicStatus.completed).isCompleted, isTrue);
    });
  });

  test('projects onto a progress leaf', () {
    final GoalProgressLeaf leaf = topic(
      status: RoadmapTopicStatus.completed,
      weight: 3,
    ).toProgressLeaf();
    expect(leaf.eligible, isTrue);
    expect(leaf.completed, isTrue);
    expect(leaf.weight, 3);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final RoadmapTopic base = topic();
      final RoadmapTopic updated = base.copyWith(
        title: 'Renamed',
        status: RoadmapTopicStatus.inProgress,
        weight: 5,
        estimateSec: 3600,
        rank: GoalRank.parse('z'),
        revision: 9,
        updatedAtUtc: 4242,
      );
      expect(updated.title, 'Renamed');
      expect(updated.status, RoadmapTopicStatus.inProgress);
      expect(updated.weight, 5);
      expect(updated.estimateSec, 3600);
      expect(updated.rank, GoalRank.parse('z'));
      expect(updated.revision, 9);
      expect(updated.updatedAtUtc, 4242);
      expect(updated.id, base.id);
      expect(updated.sectionId, base.sectionId);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('leaves clearable fields unchanged by default', () {
      final RoadmapTopic base = topic(
        weight: 2,
        estimateSec: 10,
      ).copyWith(noteId: NoteId('note-1'), completedAtUtc: 3, deletedAtUtc: 4);
      final RoadmapTopic same = base.copyWith(title: 'x');
      expect(same.weight, 2);
      expect(same.estimateSec, 10);
      expect(same.noteId, NoteId('note-1'));
      expect(same.completedAtUtc, 3);
      expect(same.deletedAtUtc, 4);
    });

    test('clears clearable fields when passed null', () {
      final RoadmapTopic base = topic(
        weight: 2,
        estimateSec: 10,
      ).copyWith(noteId: NoteId('note-1'), completedAtUtc: 3, deletedAtUtc: 4);
      final RoadmapTopic cleared = base.copyWith(
        weight: null,
        estimateSec: null,
        noteId: null,
        completedAtUtc: null,
        deletedAtUtc: null,
      );
      expect(cleared.weight, isNull);
      expect(cleared.estimateSec, isNull);
      expect(cleared.noteId, isNull);
      expect(cleared.completedAtUtc, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(RoadmapTopic.unchanged, isNotNull);
    });
  });
}
