import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/goals/domain/goal_status.dart';

/// Goal lifecycle status wire decoding and terminal classification
/// (R-GOAL-002, R-GOAL-007).
void main() {
  test('wire round-trips for every value', () {
    for (final GoalStatus status in GoalStatus.values) {
      expect(GoalStatus.fromWire(status.wire), status);
    }
  });

  test('rejects an unknown wire value', () {
    expect(() => GoalStatus.fromWire('deleted'), throwsFormatException);
  });

  test('isTerminal is true only for achieved and abandoned', () {
    expect(GoalStatus.achieved.isTerminal, isTrue);
    expect(GoalStatus.abandoned.isTerminal, isTrue);
    expect(GoalStatus.active.isTerminal, isFalse);
    expect(GoalStatus.onHold.isTerminal, isFalse);
  });
}
