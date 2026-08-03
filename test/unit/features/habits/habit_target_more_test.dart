import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/habits/domain/habit_target.dart';

/// Value equality and hashing for [HabitTarget] (R-HABIT-002, R-HABIT-003).
void main() {
  test('equal targets compare equal and share a hash code', () {
    final HabitTarget a = HabitTarget.quantity(targetValue: 2000, unit: 'ml');
    final HabitTarget b = HabitTarget.quantity(targetValue: 2000, unit: 'ml');
    expect(a, b);
    expect(a.hashCode, b.hashCode);
  });

  test('targets differing in value are not equal', () {
    expect(HabitTarget.count(3), isNot(HabitTarget.count(4)));
  });

  test('targets differing in unit are not equal', () {
    expect(
      HabitTarget.quantity(targetValue: 1, unit: 'ml'),
      isNot(HabitTarget.quantity(targetValue: 1, unit: 'g')),
    );
  });

  test('targets differing in display unit are not equal', () {
    expect(
      HabitTarget.duration(targetSeconds: 60, displayUnit: 'minutes'),
      isNot(HabitTarget.duration(targetSeconds: 60, displayUnit: 'seconds')),
    );
  });

  test('targets differing in kind are not equal', () {
    expect(HabitTarget.boolean(), isNot(HabitTarget.abstinence()));
  });

  test('a target is not equal to a non-target value', () {
    expect(HabitTarget.boolean() == Object(), isFalse);
  });

  test('isNumeric is true only for count, duration, and quantity', () {
    expect(HabitTargetKind.count.isNumeric, isTrue);
    expect(HabitTargetKind.duration.isNumeric, isTrue);
    expect(HabitTargetKind.quantity.isNumeric, isTrue);
    expect(HabitTargetKind.boolean.isNumeric, isFalse);
    expect(HabitTargetKind.abstinence.isNumeric, isFalse);
  });
}
