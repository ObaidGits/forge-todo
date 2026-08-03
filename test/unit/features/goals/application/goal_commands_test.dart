import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/goals/application/goal_commands.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/domain/goal_status.dart';

/// Goal command input value types: partial-update sentinels and emptiness
/// checks (R-GOAL-002, R-GOAL-004, R-GOAL-005).
void main() {
  test('Opt wraps an explicit value including null', () {
    expect(const Opt<String?>('x').value, 'x');
    expect(const Opt<String?>(null).value, isNull);
  });

  test('CreateGoalInput exposes its required and defaulted fields', () {
    final CreateGoalInput input = CreateGoalInput(
      lifeAreaId: LifeAreaId('area-1'),
      title: 'Goal',
    );
    expect(input.title, 'Goal');
    expect(input.status, GoalStatus.active);
    expect(input.progressMode, GoalProgressMode.manual);
    expect(input.outcomeMd, '');
    expect(input.tagIds, isEmpty);
    expect(input.manualProgress, isNull);
  });

  group('UpdateGoalInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateGoalInput().isEmpty, isTrue);
    });

    test('is false when title is set', () {
      expect(const UpdateGoalInput(title: 'x').isEmpty, isFalse);
    });

    test('is false when outcomeMd is set', () {
      expect(const UpdateGoalInput(outcomeMd: 'x').isEmpty, isFalse);
    });

    test('is false when a clearable targetDate is set', () {
      expect(
        const UpdateGoalInput(targetDate: Opt<String?>(null)).isEmpty,
        isFalse,
      );
    });

    test('is false when a clearable noteId is set', () {
      expect(
        const UpdateGoalInput(noteId: Opt<NoteId?>(null)).isEmpty,
        isFalse,
      );
    });

    test('is false when lifeAreaId is set', () {
      expect(
        UpdateGoalInput(lifeAreaId: LifeAreaId('area-2')).isEmpty,
        isFalse,
      );
    });
  });

  test('SetProgressPolicyInput carries mode and optional manual value', () {
    const SetProgressPolicyInput manual = SetProgressPolicyInput(
      mode: GoalProgressMode.manual,
      manualValue: 0.5,
    );
    expect(manual.mode, GoalProgressMode.manual);
    expect(manual.manualValue, 0.5);

    const SetProgressPolicyInput derived = SetProgressPolicyInput(
      mode: GoalProgressMode.derived,
    );
    expect(derived.manualValue, isNull);
  });

  test('CreateMilestoneInput carries title and optional target date', () {
    const CreateMilestoneInput input = CreateMilestoneInput(
      title: 'MS',
      targetDate: '2025-01-01',
    );
    expect(input.title, 'MS');
    expect(input.targetDate, '2025-01-01');
  });

  group('UpdateMilestoneInput.isEmpty', () {
    test('is true when nothing is set', () {
      expect(const UpdateMilestoneInput().isEmpty, isTrue);
    });

    test('is false when title is set', () {
      expect(const UpdateMilestoneInput(title: 'x').isEmpty, isFalse);
    });

    test('is false when a clearable targetDate is set', () {
      expect(
        const UpdateMilestoneInput(targetDate: Opt<String?>(null)).isEmpty,
        isFalse,
      );
    });
  });

  test('MoveInput carries optional neighbour ranks', () {
    const MoveInput input = MoveInput(beforeRank: 'a', afterRank: 'c');
    expect(input.beforeRank, 'a');
    expect(input.afterRank, 'c');
    expect(const MoveInput().beforeRank, isNull);
  });
}
