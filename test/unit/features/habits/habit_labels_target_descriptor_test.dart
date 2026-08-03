import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/habits/presentation/habit_labels.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// Verifies the neutral, unit- and period-named target descriptor
/// (UXR-SCR-006, UXR-FND-005, R-HABIT-001, R-HABIT-002). The descriptor states
/// the scheduled target factually with its unit and its period and never uses
/// pressure, guilt, or streak-shaming language.
void main() {
  final AppLocalizationsEn l10n = AppLocalizationsEn();

  HabitSummary summary({
    required String targetKindWire,
    required String frequencyWire,
    int? targetValue,
    String? unit,
    String? displayUnit,
  }) => HabitSummary(
    habitId: 'h-1',
    title: 'Habit',
    targetKindWire: targetKindWire,
    frequencyWire: frequencyWire,
    isPaused: false,
    targetValue: targetValue,
    unit: unit,
    displayUnit: displayUnit,
  );

  test('boolean target is named with its period', () {
    expect(
      HabitLabels.targetDescriptor(
        l10n,
        summary(
          targetKindWire: kHabitTargetBoolean,
          frequencyWire: kHabitFrequencyDaily,
        ),
      ),
      'Check in each day',
    );
  });

  test('count target names its implicit unit (times) and period', () {
    expect(
      HabitLabels.targetDescriptor(
        l10n,
        summary(
          targetKindWire: kHabitTargetCount,
          frequencyWire: kHabitFrequencyWeekly,
          targetValue: 5,
        ),
      ),
      '5 times each week',
    );
  });

  test('count target of one uses the singular plural branch', () {
    expect(
      HabitLabels.targetDescriptor(
        l10n,
        summary(
          targetKindWire: kHabitTargetCount,
          frequencyWire: kHabitFrequencyDaily,
          targetValue: 1,
        ),
      ),
      '1 time each day',
    );
  });

  test(
    'duration target is shown in its display unit, not canonical seconds',
    () {
      expect(
        HabitLabels.targetDescriptor(
          l10n,
          summary(
            targetKindWire: kHabitTargetDuration,
            frequencyWire: kHabitFrequencyDaily,
            targetValue: 1800,
            displayUnit: 'minutes',
          ),
        ),
        '30 minutes each day',
      );
    },
  );

  test('quantity target names its unit and period', () {
    expect(
      HabitLabels.targetDescriptor(
        l10n,
        summary(
          targetKindWire: kHabitTargetQuantity,
          frequencyWire: kHabitFrequencyMonthly,
          targetValue: 8,
          unit: 'glasses',
        ),
      ),
      '8 glasses each month',
    );
  });

  test('abstinence target uses neutral, non-shaming copy', () {
    final String descriptor = HabitLabels.targetDescriptor(
      l10n,
      summary(
        targetKindWire: kHabitTargetAbstinence,
        frequencyWire: kHabitFrequencyDaily,
      ),
    );
    expect(descriptor, 'Stay clear each day');
    // No guilt/shaming vocabulary in the neutral copy (UXR-FND-005).
    expect(descriptor.toLowerCase(), isNot(contains('fail')));
    expect(descriptor.toLowerCase(), isNot(contains('miss')));
  });
}
