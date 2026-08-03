import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/domain/checklist_item.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';

/// Checklist item aggregate construction, validation, and copyWith semantics
/// (R-GOAL-003, R-GOAL-004).
void main() {
  ChecklistItem item() => ChecklistItem(
    id: ChecklistItemId('ci-1'),
    profileId: ProfileId('prof-1'),
    roadmapTopicId: RoadmapTopicId('topic-1'),
    text: 'Write the spec',
    rank: GoalRank.initial,
    createdAtUtc: 100,
    updatedAtUtc: 200,
  );

  test('rejects an empty text', () {
    expect(
      () => ChecklistItem(
        id: ChecklistItemId('ci-1'),
        profileId: ProfileId('prof-1'),
        roadmapTopicId: RoadmapTopicId('topic-1'),
        text: '   ',
        rank: GoalRank.initial,
        createdAtUtc: 0,
        updatedAtUtc: 0,
      ),
      throwsFormatException,
    );
  });

  test('checked and deleted flags reflect their instants', () {
    expect(item().isChecked, isFalse);
    expect(item().isDeleted, isFalse);
    final ChecklistItem changed = item().copyWith(
      checkedAtUtc: 5,
      deletedAtUtc: 6,
    );
    expect(changed.isChecked, isTrue);
    expect(changed.isDeleted, isTrue);
  });

  group('copyWith', () {
    test('updates scalar fields and keeps identity fields', () {
      final ChecklistItem base = item();
      final ChecklistItem updated = base.copyWith(
        text: 'Rewrite',
        rank: GoalRank.parse('z'),
        revision: 2,
        updatedAtUtc: 321,
      );
      expect(updated.text, 'Rewrite');
      expect(updated.rank, GoalRank.parse('z'));
      expect(updated.revision, 2);
      expect(updated.updatedAtUtc, 321);
      expect(updated.id, base.id);
      expect(updated.roadmapTopicId, base.roadmapTopicId);
      expect(updated.createdAtUtc, base.createdAtUtc);
    });

    test('leaves clearable fields unchanged by default', () {
      final ChecklistItem base = item().copyWith(
        checkedAtUtc: 3,
        deletedAtUtc: 4,
      );
      final ChecklistItem same = base.copyWith(text: 'x');
      expect(same.checkedAtUtc, 3);
      expect(same.deletedAtUtc, 4);
    });

    test('clears clearable fields when passed null', () {
      final ChecklistItem base = item().copyWith(
        checkedAtUtc: 3,
        deletedAtUtc: 4,
      );
      final ChecklistItem cleared = base.copyWith(
        checkedAtUtc: null,
        deletedAtUtc: null,
      );
      expect(cleared.checkedAtUtc, isNull);
      expect(cleared.deletedAtUtc, isNull);
    });

    test('exposes the unchanged sentinel', () {
      expect(ChecklistItem.unchanged, isNotNull);
    });
  });
}
