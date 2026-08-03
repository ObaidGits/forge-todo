import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/application/goal_commands.dart' show Opt;
import 'package:forge/features/goals/application/roadmap_commands.dart';
import 'package:forge/features/goals/domain/roadmap_status.dart';
import 'package:forge/features/goals/domain/roadmap_topic_status.dart';

/// Roadmap command input value types: defaults and emptiness checks
/// (R-GOAL-001, R-GOAL-003, R-GOAL-004).
void main() {
  test('CreateRoadmapInput defaults status to active', () {
    const CreateRoadmapInput input = CreateRoadmapInput(title: 'Plan');
    expect(input.title, 'Plan');
    expect(input.status, RoadmapStatus.active);
    expect(input.targetDate, isNull);
  });

  group('UpdateRoadmapInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateRoadmapInput().isEmpty, isTrue);
    });

    test('is false when title is set', () {
      expect(const UpdateRoadmapInput(title: 'x').isEmpty, isFalse);
    });

    test('is false when status is set', () {
      expect(
        const UpdateRoadmapInput(status: RoadmapStatus.archived).isEmpty,
        isFalse,
      );
    });

    test('is false when a clearable targetDate is set', () {
      expect(
        const UpdateRoadmapInput(targetDate: Opt<String?>(null)).isEmpty,
        isFalse,
      );
    });
  });

  test('CreateSectionInput carries a title', () {
    expect(const CreateSectionInput(title: 'Sec').title, 'Sec');
  });

  group('UpdateSectionInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateSectionInput().isEmpty, isTrue);
    });

    test('is false when title is set', () {
      expect(const UpdateSectionInput(title: 'x').isEmpty, isFalse);
    });
  });

  test('CreateTopicInput defaults status to open', () {
    const CreateTopicInput input = CreateTopicInput(title: 'Topic');
    expect(input.title, 'Topic');
    expect(input.status, RoadmapTopicStatus.open);
    expect(input.weight, isNull);
    expect(input.estimateSec, isNull);
    expect(input.noteId, isNull);
  });

  group('UpdateTopicInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateTopicInput().isEmpty, isTrue);
    });

    test('is false when title is set', () {
      expect(const UpdateTopicInput(title: 'x').isEmpty, isFalse);
    });

    test('is false when a clearable weight is set', () {
      expect(const UpdateTopicInput(weight: Opt<num?>(null)).isEmpty, isFalse);
    });

    test('is false when a clearable estimateSec is set', () {
      expect(
        const UpdateTopicInput(estimateSec: Opt<int?>(null)).isEmpty,
        isFalse,
      );
    });

    test('is false when a clearable noteId is set', () {
      expect(
        const UpdateTopicInput(noteId: Opt<NoteId?>(null)).isEmpty,
        isFalse,
      );
    });
  });

  test('CreateChecklistItemInput carries text', () {
    expect(const CreateChecklistItemInput(text: 'do').text, 'do');
  });

  group('UpdateChecklistItemInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateChecklistItemInput().isEmpty, isTrue);
    });

    test('is false when text is set', () {
      expect(const UpdateChecklistItemInput(text: 'x').isEmpty, isFalse);
    });
  });

  test('LinkTopicEntityInput carries the target type and id', () {
    const LinkTopicEntityInput input = LinkTopicEntityInput(
      targetType: 'task',
      targetId: 'task-1',
    );
    expect(input.targetType, 'task');
    expect(input.targetId, 'task-1');
  });
}
