import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/habits/domain/habit_metric_policy.dart';

/// Presentation-safe occurrence-view outcome mapping (R-HABIT-003,
/// R-HABIT-004).
void main() {
  HabitOccurrenceView view({
    required String statusWire,
    bool isPaused = false,
  }) => HabitOccurrenceView(
    occurrenceKey: '2024-06-03',
    anchorIso: '2024-06-03',
    statusWire: statusWire,
    normalizedTotal: 0,
    isPaused: isPaused,
  );

  group('HabitOccurrenceView.outcome', () {
    test('maps a paused occurrence regardless of status', () {
      expect(
        view(statusWire: 'completed', isPaused: true).outcome,
        HabitPeriodOutcome.paused,
      );
    });

    test('maps a completed status', () {
      expect(
        view(statusWire: 'completed').outcome,
        HabitPeriodOutcome.completed,
      );
    });

    test('maps a missed status', () {
      expect(view(statusWire: 'missed').outcome, HabitPeriodOutcome.missed);
    });

    test('maps a skipped status', () {
      expect(view(statusWire: 'skipped').outcome, HabitPeriodOutcome.skipped);
    });

    test('maps an unknown/open status to open', () {
      expect(view(statusWire: 'open').outcome, HabitPeriodOutcome.open);
    });
  });
}
